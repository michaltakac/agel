//! The net domain on a machine with an Ethernet device: the driver, and
//! smoltcp's TCP/IP over it. The world asks for sockets by number; it never
//! sees a packet.
#![no_std]
#![no_main]

use core::cell::UnsafeCell;
use core::ptr;

use agel_microkit::microkit::{notify, Channel, MessageInfo};
use agel_os::layout::{DEVICE, DMA, NET_BYTES, NET_IN, NET_OUT};
use agel_os::protocol::{answer, arguments, net};
use agel_os::sys;
use agel_os::virtio::{self, Queue};
use smoltcp::iface::{Config, Interface, SocketHandle, SocketSet, SocketStorage};
use smoltcp::phy::{Device, DeviceCapabilities, Medium, RxToken, TxToken};
use smoltcp::socket::{dhcpv4, dns, tcp};
use smoltcp::time::Instant;
use smoltcp::wire::{EthernetAddress, IpAddress, IpCidr, IpEndpoint, Ipv4Address, Ipv4Cidr};

agel_os::stop_on_panic!();

const WORLD: Channel = 0;
const CLOCK: Channel = 1;
const DEVICE_IRQ: Channel = 2;

/// Patched by the Microkit tool with the DMA region's physical address.
#[no_mangle]
#[link_section = ".data"]
static mut dma_physical: u64 = 0;

const RING: usize = 64;
const PACKET: usize = 2048;
/// Before each packet: no offloads, one buffer.
const PACKET_HEADER: usize = 12;
const MAC_FEATURE: u64 = 1 << 5;
const RECEIVE_BUFFERS: usize = 0x1_0000;
const SEND_BUFFERS: usize = RECEIVE_BUFFERS + RING * PACKET;

struct Ethernet {
    receive: Queue<RING>,
    send: Queue<RING>,
    /// Send buffers no packet is in, a bit each.
    free: u64,
    physical: u64,
    address: EthernetAddress,
}

impl Ethernet {
    unsafe fn new() -> Option<Self> {
        unsafe {
            virtio::negotiate(DEVICE, virtio::NETWORK, MAC_FEATURE)?;
            let physical = (&raw const dma_physical).read_volatile();
            let receive = Queue::new(DEVICE, 0, DMA, physical)?;
            let second = Queue::<RING>::BYTES;
            let send = Queue::new(DEVICE, 1, DMA + second, physical + second as u64)?;
            virtio::start(DEVICE);
            let mut address = [0; 6];
            for (index, byte) in address.iter_mut().enumerate() {
                *byte = ((DEVICE + virtio::CONFIG + index) as *const u8).read_volatile();
            }
            let mut ethernet = Self {
                receive,
                send,
                free: u64::MAX,
                physical,
                address: EthernetAddress(address),
            };
            for index in 0..RING {
                ethernet.lend(index);
            }
            Some(ethernet)
        }
    }

    /// Give receive buffer `index` back to the device.
    fn lend(&mut self, index: usize) {
        let at = self.physical + (RECEIVE_BUFFERS + index * PACKET) as u64;
        self.receive
            .describe(index, at, PACKET as u32, virtio::WRITE, 0);
        self.receive.offer(index);
    }
}

/// A packet that arrived, copied out so its buffer is back with the device.
struct Arrived {
    bytes: [u8; PACKET],
    length: usize,
}

impl RxToken for Arrived {
    fn consume<R, F: FnOnce(&[u8]) -> R>(self, f: F) -> R {
        f(&self.bytes[..self.length])
    }
}

struct Leaving<'a>(&'a mut Ethernet);

impl TxToken for Leaving<'_> {
    fn consume<R, F: FnOnce(&mut [u8]) -> R>(self, length: usize, f: F) -> R {
        let device = self.0;
        // `receive` and `transmit` hand out a token only with a buffer free.
        let index = (device.free.trailing_zeros() as usize).min(RING - 1);
        device.free &= !(1 << index);
        let offset = SEND_BUFFERS + index * PACKET;
        let length = length.min(PACKET - PACKET_HEADER);
        // Safety: buffer `index` is this domain's until it is offered.
        let buffer = unsafe {
            core::slice::from_raw_parts_mut((DMA + offset) as *mut u8, PACKET_HEADER + length)
        };
        buffer[..PACKET_HEADER].fill(0);
        let out = f(&mut buffer[PACKET_HEADER..]);
        let at = device.physical + offset as u64;
        device
            .send
            .describe(index, at, (PACKET_HEADER + length) as u32, 0, 0);
        device.send.offer(index);
        out
    }
}

impl Ethernet {
    fn reclaim(&mut self) {
        while let Some((index, _)) = self.send.finished() {
            self.free |= 1 << index;
        }
    }
}

impl Device for Ethernet {
    type RxToken<'a> = Arrived;
    type TxToken<'a> = Leaving<'a>;

    fn receive(&mut self, _now: Instant) -> Option<(Arrived, Leaving<'_>)> {
        self.reclaim();
        if self.free == 0 {
            return None;
        }
        let (index, wrote) = self.receive.finished()?;
        let length = wrote
            .saturating_sub(PACKET_HEADER)
            .min(PACKET - PACKET_HEADER);
        let mut arrived = Arrived {
            bytes: [0; PACKET],
            length,
        };
        // Safety: the device has finished with this buffer.
        unsafe {
            ptr::copy_nonoverlapping(
                (DMA + RECEIVE_BUFFERS + index * PACKET + PACKET_HEADER) as *const u8,
                arrived.bytes.as_mut_ptr(),
                length,
            );
        }
        self.lend(index);
        Some((arrived, Leaving(self)))
    }

    fn transmit(&mut self, _now: Instant) -> Option<Leaving<'_>> {
        self.reclaim();
        (self.free != 0).then_some(Leaving(self))
    }

    fn capabilities(&self) -> DeviceCapabilities {
        let mut capabilities = DeviceCapabilities::default();
        capabilities.medium = Medium::Ethernet;
        capabilities.max_transmission_unit = 1514;
        capabilities
    }
}

const BUFFER: usize = 0x1_0000;
/// Sockets waiting for each listener's next connections.
const BACKLOG: usize = 6;
/// How long a closed connection may make no progress.
const LEAVING_US: u64 = 10_000_000;
const STORAGE: usize = net::SOCKETS + 2;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Slot {
    Free,
    /// Waiting for a connection for this listener.
    Waiting(usize),
    /// The world's.
    Held,
    /// Closed by the world, sending what is left.
    Leaving,
}

struct Stack {
    ethernet: Ethernet,
    interface: Interface,
    sockets: SocketSet<'static>,
    handles: [SocketHandle; net::SOCKETS],
    slots: [Slot; net::SOCKETS],
    /// When a slot in `Leaving` is given up on, in microseconds, unless
    /// what it has left to send (`left`) gets less before then.
    until: [u64; net::SOCKETS],
    left: [usize; net::SOCKETS],
    ports: [u16; net::LISTENERS],
    dhcp: SocketHandle,
    names: SocketHandle,
    query: Option<([u8; 255], usize, dns::QueryHandle)>,
    address: u32,
    gateway: u32,
    next_port: u16,
}

struct Shared(UnsafeCell<Option<Stack>>);
// Safety: a protection domain is one thread.
unsafe impl Sync for Shared {}
static STACK: Shared = Shared(UnsafeCell::new(None));

static mut STORAGES: [SocketStorage<'static>; STORAGE] = [SocketStorage::EMPTY; STORAGE];
static mut RECEIVED: [[u8; BUFFER]; net::SOCKETS] = [[0; BUFFER]; net::SOCKETS];
static mut SENDING: [[u8; BUFFER]; net::SOCKETS] = [[0; BUFFER]; net::SOCKETS];
static mut QUERIES: [Option<dns::DnsQuery>; 1] = [None];

fn now() -> Instant {
    Instant::from_micros(sys::microseconds() as i64)
}

impl Stack {
    unsafe fn new() -> Option<Self> {
        unsafe {
            let mut ethernet = Ethernet::new()?;
            let mut config = Config::new(ethernet.address.into());
            config.random_seed = sys::counter();
            let interface = Interface::new(config, &mut ethernet, now());
            let mut sockets = SocketSet::new((&raw mut STORAGES).as_mut()?.as_mut_slice());
            let handles = core::array::from_fn(|index| {
                let receive = (&raw mut RECEIVED[index]).as_mut().map(|b| &mut b[..]);
                let send = (&raw mut SENDING[index]).as_mut().map(|b| &mut b[..]);
                let mut socket = tcp::Socket::new(
                    tcp::SocketBuffer::new(receive.unwrap_or_default()),
                    tcp::SocketBuffer::new(send.unwrap_or_default()),
                );
                socket.set_nagle_enabled(false);
                socket.set_ack_delay(None);
                sockets.add(socket)
            });
            let dhcp = sockets.add(dhcpv4::Socket::new());
            let names = sockets.add(dns::Socket::new(
                &[],
                (&raw mut QUERIES).as_mut()?.as_mut_slice(),
            ));
            Some(Self {
                ethernet,
                interface,
                sockets,
                handles,
                slots: [Slot::Free; net::SOCKETS],
                until: [0; net::SOCKETS],
                left: [0; net::SOCKETS],
                ports: [0; net::LISTENERS],
                dhcp,
                names,
                query: None,
                address: 0,
                gateway: 0,
                next_port: 49152 + (sys::counter() % 8192) as u16,
            })
        }
    }

    fn socket(&mut self, slot: usize) -> &mut tcp::Socket<'static> {
        self.sockets.get_mut(self.handles[slot])
    }

    /// Take a free slot, its socket reset.
    fn claim(&mut self, state: Slot) -> Option<usize> {
        let slot = self.slots.iter().position(|slot| *slot == Slot::Free)?;
        self.slots[slot] = state;
        self.socket(slot).abort();
        Some(slot)
    }

    fn poll(&mut self) {
        while self
            .interface
            .poll(now(), &mut self.ethernet, &mut self.sockets)
            != smoltcp::iface::PollResult::None
        {
            self.configure();
        }
        self.configure();
        self.tend();
    }

    /// Take the address, route and name servers DHCP gives.
    fn configure(&mut self) {
        let event = self.sockets.get_mut::<dhcpv4::Socket>(self.dhcp).poll();
        let Some(event) = event else { return };
        let (address, router, servers) = match event {
            dhcpv4::Event::Configured(config) => (
                Some(config.address),
                config.router,
                config.dns_servers.iter().copied().collect::<Servers>(),
            ),
            dhcpv4::Event::Deconfigured => (None, None, Servers::default()),
        };
        self.interface.update_ip_addrs(|addresses| {
            addresses.clear();
            if let Some(address) = address {
                let _ = addresses.push(IpCidr::Ipv4(address));
            }
        });
        let routes = self.interface.routes_mut();
        routes.remove_default_ipv4_route();
        if let Some(router) = router {
            let _ = routes.add_default_ipv4_route(router);
        }
        self.address = address.map_or(0, |a: Ipv4Cidr| u32::from(a.address()));
        self.gateway = router.map_or(0, u32::from);
        self.sockets
            .get_mut::<dns::Socket>(self.names)
            .update_servers(&servers.0[..servers.1]);
    }

    /// Keep each listener's backlog full and give up slots that are done.
    fn tend(&mut self) {
        let time = sys::microseconds();
        for slot in 0..net::SOCKETS {
            let held = self.slots[slot];
            let open = self.socket(slot).is_open();
            match held {
                Slot::Leaving => {
                    let state = self.socket(slot).state();
                    let left = self.socket(slot).send_queue();
                    if left < self.left[slot] {
                        self.left[slot] = left;
                        self.until[slot] = time + LEAVING_US;
                    }
                    if matches!(state, tcp::State::Closed | tcp::State::TimeWait)
                        || time > self.until[slot]
                    {
                        self.socket(slot).abort();
                        self.slots[slot] = Slot::Free;
                    }
                }
                // Reset before anyone accepted it: listen again.
                Slot::Waiting(listener) if !open => {
                    let port = self.ports[listener];
                    let _ = self.socket(slot).listen(port);
                }
                _ => {}
            }
        }
        for listener in 0..net::LISTENERS {
            let port = self.ports[listener];
            if port == 0 {
                continue;
            }
            let waiting = (0..net::SOCKETS)
                .filter(|slot| self.slots[*slot] == Slot::Waiting(listener))
                .count();
            for _ in waiting..BACKLOG {
                let Some(slot) = self.claim(Slot::Waiting(listener)) else {
                    break;
                };
                let _ = self.socket(slot).listen(port);
            }
        }
    }

    fn arrived(&mut self, listener: usize) -> Option<usize> {
        (0..net::SOCKETS).find(|slot| {
            self.slots[*slot] == Slot::Waiting(listener)
                && matches!(
                    self.socket(*slot).state(),
                    tcp::State::Established | tcp::State::CloseWait
                )
        })
    }

    fn ready(&mut self) -> (u64, u64) {
        let mut readable = 0;
        for slot in 0..net::SOCKETS {
            if self.slots[slot] == Slot::Held {
                let socket = self.socket(slot);
                let connecting = matches!(
                    socket.state(),
                    tcp::State::SynSent | tcp::State::SynReceived
                );
                if socket.can_recv() || (!socket.may_recv() && !connecting) {
                    readable |= 1 << slot;
                }
            }
        }
        let mut waiting = 0;
        for listener in 0..net::LISTENERS {
            if self.arrived(listener).is_some() {
                waiting |= 1 << listener;
            }
        }
        (readable, waiting)
    }

    fn held(&self, slot: u64) -> Option<usize> {
        let slot = usize::try_from(slot).ok()?;
        (self.slots.get(slot) == Some(&Slot::Held)).then_some(slot)
    }

    fn resolve(&mut self, length: usize) -> [u64; 4] {
        let length = length.min(255);
        let mut name = [0; 255];
        // Safety: the shared page is mapped here.
        unsafe {
            ptr::copy_nonoverlapping(NET_OUT as *const u8, name.as_mut_ptr(), length);
        }
        let asked = self
            .query
            .as_ref()
            .is_some_and(|(asked, size, _)| *size == length && asked[..length] == name[..length]);
        let socket = self.sockets.get_mut::<dns::Socket>(self.names);
        if !asked {
            if let Some((_, _, old)) = self.query.take() {
                socket.cancel_query(old);
            }
            let Ok(text) = core::str::from_utf8(&name[..length]) else {
                return [net::FAILED, 0, 0, 0];
            };
            let started = socket.start_query(
                self.interface.context(),
                text,
                smoltcp::wire::DnsQueryType::A,
            );
            return match started {
                Ok(query) => {
                    self.query = Some((name, length, query));
                    [net::RESOLVING, 0, 0, 0]
                }
                Err(_) => [net::FAILED, 0, 0, 0],
            };
        }
        let Some((_, _, query)) = &self.query else {
            return [net::FAILED, 0, 0, 0];
        };
        match socket.get_query_result(*query) {
            Err(dns::GetQueryResultError::Pending) => [net::RESOLVING, 0, 0, 0],
            outcome => {
                self.query = None;
                outcome
                    .ok()
                    .and_then(|addresses| {
                        addresses.iter().find_map(|address| match address {
                            IpAddress::Ipv4(address) => Some(u64::from(u32::from(*address))),
                            #[allow(unreachable_patterns)]
                            _ => None,
                        })
                    })
                    .map_or([net::FAILED, 0, 0, 0], |a| [net::RESOLVED, a, 0, 0])
            }
        }
    }

    fn serve(&mut self, operation: u64, words: [u64; 4]) -> [u64; 4] {
        const NOTHING: [u64; 4] = [net::NONE, 0, 0, 0];
        match operation {
            net::LISTEN => {
                let port = words[0] as u16;
                let free = self.ports.iter().position(|taken| *taken == 0);
                let (Some(listener), false) = (free, port == 0 || self.ports.contains(&port))
                else {
                    return NOTHING;
                };
                self.ports[listener] = port;
                self.tend();
                [listener as u64, 0, 0, 0]
            }
            net::UNLISTEN => {
                let listener = words[0] as usize;
                if listener < net::LISTENERS {
                    self.ports[listener] = 0;
                    for slot in 0..net::SOCKETS {
                        if self.slots[slot] == Slot::Waiting(listener) {
                            self.socket(slot).abort();
                            self.slots[slot] = Slot::Free;
                        }
                    }
                }
                [0; 4]
            }
            net::RESET => {
                self.ports = [0; net::LISTENERS];
                for slot in 0..net::SOCKETS {
                    self.socket(slot).abort();
                    self.slots[slot] = Slot::Free;
                }
                [0; 4]
            }
            net::ACCEPT => {
                let Some(slot) = self.arrived(words[0] as usize) else {
                    return NOTHING;
                };
                self.slots[slot] = Slot::Held;
                let peer = match self.socket(slot).remote_endpoint() {
                    Some(IpEndpoint {
                        addr: IpAddress::Ipv4(address),
                        ..
                    }) => u32::from(address),
                    _ => 0,
                };
                self.tend();
                [slot as u64, u64::from(peer), 0, 0]
            }
            net::CONNECT => {
                let Some(slot) = self.claim(Slot::Held) else {
                    return NOTHING;
                };
                let remote = IpEndpoint::new(
                    IpAddress::Ipv4(Ipv4Address::from(words[0] as u32)),
                    words[1] as u16,
                );
                self.next_port = self.next_port.checked_add(1).unwrap_or(49152).max(49152);
                let local = self.next_port;
                let handle = self.handles[slot];
                let socket = self.sockets.get_mut::<tcp::Socket>(handle);
                socket.set_timeout(None);
                if socket
                    .connect(self.interface.context(), remote, local)
                    .is_err()
                {
                    self.slots[slot] = Slot::Free;
                    return NOTHING;
                }
                [slot as u64, 0, 0, 0]
            }
            net::STATE => {
                let Some(slot) = self.held(words[0]) else {
                    return [net::CLOSED, 0, 0, 0];
                };
                let state = match self.socket(slot).state() {
                    tcp::State::SynSent | tcp::State::SynReceived => net::CONNECTING,
                    tcp::State::Established | tcp::State::CloseWait => net::OPEN,
                    _ => net::CLOSED,
                };
                [state, 0, 0, 0]
            }
            net::RECEIVE => {
                let Some(slot) = self.held(words[0]) else {
                    return [0, 1, 0, 0];
                };
                let most = (words[1] as usize).min(NET_BYTES);
                // Safety: the shared page is mapped here and is this long.
                let page = unsafe { core::slice::from_raw_parts_mut(NET_IN as *mut u8, most) };
                let socket = self.socket(slot);
                let mut length = 0;
                while length < most {
                    match socket.recv_slice(&mut page[length..]) {
                        Ok(0) | Err(_) => break,
                        Ok(count) => length += count,
                    }
                }
                let ended = !socket.may_recv() && !socket.can_recv();
                [length as u64, u64::from(ended), 0, 0]
            }
            net::SEND => {
                let Some(slot) = self.held(words[0]) else {
                    return NOTHING;
                };
                let length = (words[1] as usize).min(NET_BYTES);
                // Safety: as above.
                let page = unsafe { core::slice::from_raw_parts(NET_OUT as *const u8, length) };
                match self.socket(slot).send_slice(page) {
                    Ok(taken) => [taken as u64, 0, 0, 0],
                    Err(_) => NOTHING,
                }
            }
            net::CLOSE => {
                if let Some(slot) = self.held(words[0]) {
                    self.socket(slot).close();
                    self.slots[slot] = Slot::Leaving;
                    self.left[slot] = self.socket(slot).send_queue();
                    self.until[slot] = sys::microseconds() + LEAVING_US;
                }
                [0; 4]
            }
            net::READY => {
                let (sockets, listeners) = self.ready();
                [sockets, listeners, 0, 0]
            }
            net::STATUS => [u64::from(self.address), u64::from(self.gateway), 0, 0],
            net::RESOLVE => self.resolve(words[0] as usize),
            _ => NOTHING,
        }
    }
}

/// Up to three name servers.
struct Servers([IpAddress; 3], usize);

impl Default for Servers {
    fn default() -> Self {
        Self([IpAddress::Ipv4(Ipv4Address::UNSPECIFIED); 3], 0)
    }
}

impl FromIterator<Ipv4Address> for Servers {
    fn from_iter<I: IntoIterator<Item = Ipv4Address>>(iter: I) -> Self {
        let mut servers = Self::default();
        for address in iter.into_iter().take(3) {
            servers.0[servers.1] = IpAddress::Ipv4(address);
            servers.1 += 1;
        }
        servers
    }
}

fn poll_and_tell() {
    // Safety: one thread.
    if let Some(stack) = unsafe { &mut *STACK.0.get() } {
        stack.poll();
        if stack.ready() != (0, 0) {
            // Safety: a channel of this domain.
            unsafe { notify(WORLD) };
        }
    }
}

#[no_mangle]
pub extern "C" fn init() {
    // Safety: one thread; the device and DMA regions are this domain's.
    unsafe { *STACK.0.get() = Stack::new() };
    poll_and_tell();
}

#[no_mangle]
pub extern "C" fn notified(channel: Channel) {
    if channel == DEVICE_IRQ {
        // Safety: this domain's device.
        unsafe { virtio::acknowledge(DEVICE) };
        sys::irq_ack(DEVICE_IRQ);
    }
    if channel == DEVICE_IRQ || channel == CLOCK {
        poll_and_tell();
    }
}

#[no_mangle]
pub extern "C" fn protected(_channel: Channel, info: MessageInfo) -> MessageInfo {
    // Safety: one thread, inside a protected entry point.
    unsafe {
        let words = arguments(info);
        let Some(stack) = &mut *STACK.0.get() else {
            return answer([net::NONE, 0, 0, 0]);
        };
        let out = stack.serve(info.label(), words);
        if matches!(
            info.label(),
            net::SEND | net::CONNECT | net::CLOSE | net::RECEIVE | net::RESOLVE
        ) {
            stack.poll();
        }
        answer(out)
    }
}
