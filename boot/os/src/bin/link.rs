//! The net domain on a machine whose network is a serial cable: sockets
//! carried as frames to `scripts/agel-link.py`, which opens the real ones on
//! the computer at the other end. The world cannot tell this from `net.rs`.
//!
//! A frame is `~`, a kind, a socket, a two-byte length, that many bytes, and
//! a CRC-16 of all but the `~`. Either side may have `WINDOW` bytes of data
//! per socket on the way; the reader gives credit back as the data is read.
//! Each side says when it closes a socket, and its number is free again when
//! both have: what is still on the way must not reach its successor.
//! A frame that fails its CRC resets both sides: every socket closes.
#![no_std]
#![no_main]

use core::cell::UnsafeCell;
use core::ptr;

use agel_microkit::microkit::{notify, Channel, MessageInfo};
use agel_os::layout::{DEVICE, NET_BYTES, NET_IN, NET_OUT};
use agel_os::protocol::{answer, arguments, net};
use agel_os::sys::{self, read, write};

agel_os::stop_on_panic!();

const WORLD: Channel = 0;
const CLOCK: Channel = 1;
const UART: Channel = 2;

/// The Pi 4's PL011s share one page and one interrupt. UART0 is where QEMU
/// puts its first serial port; on a board that one belongs to Bluetooth and
/// UART3 (`dtoverlay=uart3`, GPIO 4 and 5) takes the cable. The link uses
/// whichever hears the relay.
const PORTS: [usize; 2] = [0x000, 0x600];
const DATA: usize = 0x00;
const FLAGS: usize = 0x18;
const LINE: usize = 0x2c;
const CONTROL: usize = 0x30;
const MASK: usize = 0x38;
const CLEAR: usize = 0x44;
const RECEIVE: u32 = (1 << 4) | (1 << 6);
const TRANSMIT: u32 = 1 << 5;

const START: u8 = b'~';
const HELLO: u8 = b'H';
const RESET: u8 = b'R';
const CONNECT: u8 = b'C';
const OPENED: u8 = b'O';
const CLOSED: u8 = b'X';
const BYTES: u8 = b'D';
const CREDIT: u8 = b'A';
const LISTEN: u8 = b'L';
const UNLISTEN: u8 = b'U';
const ARRIVED: u8 = b'N';
const QUERY: u8 = b'Q';
const FOUND: u8 = b'W';

/// Sockets below this are this side's to open, the rest the relay's.
const OURS: usize = net::SOCKETS / 2;
const WINDOW: usize = 16 * 1024;
const FRAME: usize = 1024;
const OUTGOING: usize = 64 * 1024;
/// The computer at the other end, to the world the gateway.
const RELAY: u64 = 0x7f00_0001;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Stage {
    Free,
    Connecting,
    /// The relay's, for this port, not yet accepted.
    Waiting(u16),
    Open,
    /// The world is done with it; the relay may not be.
    Closing,
}

#[derive(Clone, Copy)]
struct Socket {
    stage: Stage,
    /// The world has it.
    held: bool,
    /// The other side has closed it.
    over: bool,
    /// The other side knows that this one has.
    told: bool,
    start: usize,
    length: usize,
    /// Bytes this side may still send.
    credit: usize,
    /// Bytes read since credit was last given back.
    owed: usize,
}

const FREE: Socket = Socket {
    stage: Stage::Free,
    held: false,
    over: false,
    told: false,
    start: 0,
    length: 0,
    credit: WINDOW,
    owed: 0,
};

struct Link {
    port: Option<usize>,
    sockets: [Socket; net::SOCKETS],
    listeners: [u16; net::LISTENERS],
    frame: [u8; FRAME + 8],
    filled: usize,
    /// Frames on their way out: a ring.
    head: usize,
    queued: usize,
    epoch_at_zero: u64,
    heard: u64,
    /// The name asked about, and its answer once it is here.
    name: [u8; 255],
    name_length: usize,
    found: Option<u32>,
}

struct Shared(UnsafeCell<Link>);
// Safety: a protection domain is one thread.
unsafe impl Sync for Shared {}
static LINK: Shared = Shared(UnsafeCell::new(Link {
    port: None,
    sockets: [FREE; net::SOCKETS],
    listeners: [0; net::LISTENERS],
    frame: [0; FRAME + 8],
    filled: 0,
    head: 0,
    queued: 0,
    epoch_at_zero: 0,
    heard: 0,
    name: [0; 255],
    name_length: 0,
    found: None,
}));

struct Buffers(UnsafeCell<([[u8; WINDOW]; net::SOCKETS], [u8; OUTGOING])>);
// Safety: as above.
unsafe impl Sync for Buffers {}
static BUFFERS: Buffers = Buffers(UnsafeCell::new((
    [[0; WINDOW]; net::SOCKETS],
    [0; OUTGOING],
)));

#[allow(clippy::mut_from_ref)]
fn incoming(socket: usize) -> &'static mut [u8; WINDOW] {
    // Safety: one thread; borrowed for one copy at a time.
    unsafe { &mut (*BUFFERS.0.get()).0[socket] }
}

fn outgoing() -> &'static mut [u8; OUTGOING] {
    // Safety: as above.
    unsafe { &mut (*BUFFERS.0.get()).1 }
}

fn crc(bytes: impl Iterator<Item = u8>) -> u16 {
    bytes.fold(0xffff, |mut value, byte| {
        value ^= u16::from(byte) << 8;
        for _ in 0..8 {
            value = if value & 0x8000 != 0 {
                (value << 1) ^ 0x1021
            } else {
                value << 1
            };
        }
        value
    })
}

/// Eight bits, no parity, with the FIFOs.
const FRAMING: u32 = 0x70;

/// Whether there is a PL011 at this port at all: its line control, which
/// `listen_for_relay` has set, reads back.
fn present(port: usize) -> bool {
    // Safety: inside the device page.
    unsafe { read(DEVICE + port, LINE) == FRAMING }
}

impl Link {
    fn room(&self) -> usize {
        OUTGOING - self.queued
    }

    fn queue(&mut self, byte: u8) {
        outgoing()[(self.head + self.queued) % OUTGOING] = byte;
        self.queued += 1;
    }

    /// Queue a frame; whether there was room for it.
    fn send(&mut self, kind: u8, socket: usize, bytes: &[u8]) -> bool {
        if self.room() < bytes.len() + 7 {
            return false;
        }
        let length = (bytes.len() as u16).to_le_bytes();
        let header = [kind, socket as u8, length[0], length[1]];
        let sum = crc(header.iter().chain(bytes).copied()).to_le_bytes();
        self.queue(START);
        for byte in header.iter().chain(bytes).chain(&sum) {
            self.queue(*byte);
        }
        self.pump();
        true
    }

    /// Hand the UART what it has room for, and hear when it has more.
    fn pump(&mut self) {
        let Some(port) = self.port else {
            // Nobody has been heard yet, so nobody would hear this.
            self.queued = 0;
            return;
        };
        // Safety: this domain's device.
        unsafe {
            while self.queued > 0 && read(DEVICE + port, FLAGS) & (1 << 5) == 0 {
                write(DEVICE + port, DATA, u32::from(outgoing()[self.head]));
                self.head = (self.head + 1) % OUTGOING;
                self.queued -= 1;
            }
            let more = if self.queued > 0 { TRANSMIT } else { 0 };
            write(DEVICE + port, MASK, RECEIVE | more);
        }
    }

    fn listen_for_relay(&mut self) {
        for port in PORTS {
            // Safety: this domain's device. The speed is the firmware's.
            unsafe {
                write(DEVICE + port, LINE, FRAMING);
                write(DEVICE + port, CONTROL, 0x301);
                write(DEVICE + port, MASK, RECEIVE);
            }
        }
    }

    fn take_input(&mut self) {
        for port in PORTS {
            if self.port.is_some_and(|chosen| chosen != port) || !present(port) {
                continue;
            }
            // Safety: this domain's device.
            unsafe {
                while read(DEVICE + port, FLAGS) & (1 << 4) == 0 {
                    let byte = read(DEVICE + port, DATA) as u8;
                    self.byte(port, byte);
                }
                write(DEVICE + port, CLEAR, RECEIVE);
            }
        }
    }

    fn byte(&mut self, port: usize, byte: u8) {
        if self.filled == 0 && byte != START {
            return;
        }
        self.frame[self.filled] = byte;
        self.filled += 1;
        if self.filled < 5 {
            return;
        }
        let length = usize::from(u16::from_le_bytes([self.frame[3], self.frame[4]]));
        if length > FRAME {
            self.filled = 0;
            return;
        }
        if self.filled < length + 7 {
            return;
        }
        let frame = self.frame;
        self.filled = 0;
        let sum = u16::from_le_bytes([frame[length + 5], frame[length + 6]]);
        if sum != crc(frame[1..length + 5].iter().copied()) {
            if self.port.is_some() {
                self.reset();
                self.send(RESET, 0, &[]);
            }
            return;
        }
        self.port = Some(port);
        self.heard = sys::microseconds();
        self.frame_arrived(frame[1], usize::from(frame[2]), &frame[5..length + 5]);
    }

    /// Close everything, as far as the world can tell.
    fn reset(&mut self) {
        for socket in &mut self.sockets {
            if socket.held {
                socket.over = true;
                socket.told = true;
                socket.stage = Stage::Open;
            } else {
                *socket = FREE;
            }
        }
    }

    /// Finish closing a socket: say so, once there is room to, and free its
    /// number when the relay has said so too.
    fn settle(&mut self, socket: usize) {
        if self.sockets[socket].stage != Stage::Closing {
            return;
        }
        if !self.sockets[socket].told {
            self.sockets[socket].told = self.send(CLOSED, socket, &[]);
        }
        if self.sockets[socket].told && self.sockets[socket].over {
            self.sockets[socket] = FREE;
        }
    }

    fn close(&mut self, socket: usize) {
        let state = &mut self.sockets[socket];
        state.held = false;
        state.length = 0;
        state.stage = Stage::Closing;
        self.settle(socket);
    }

    fn frame_arrived(&mut self, kind: u8, socket: usize, bytes: &[u8]) {
        match kind {
            HELLO => {
                let mut seconds = [0; 8];
                if bytes.len() >= 8 {
                    seconds.copy_from_slice(&bytes[..8]);
                    let uptime = sys::microseconds() / 1_000_000;
                    self.epoch_at_zero = u64::from_le_bytes(seconds).saturating_sub(uptime);
                }
                // A relay that has just started knows no ports yet.
                for port in self.listeners {
                    if port != 0 {
                        self.send(LISTEN, 0, &port.to_le_bytes());
                    }
                }
                return;
            }
            RESET => {
                self.reset();
                return;
            }
            FOUND => {
                let mut address = [0; 4];
                if bytes.len() == 4 {
                    address.copy_from_slice(bytes);
                }
                self.found = Some(u32::from_be_bytes(address));
                return;
            }
            _ => {}
        }
        let Some(state) = self.sockets.get_mut(socket) else {
            return;
        };
        match kind {
            OPENED if state.stage == Stage::Connecting => state.stage = Stage::Open,
            ARRIVED if socket >= OURS && bytes.len() == 2 && state.stage == Stage::Free => {
                *state = FREE;
                state.stage = Stage::Waiting(u16::from_le_bytes([bytes[0], bytes[1]]));
            }
            CLOSED if state.stage != Stage::Free => {
                state.over = true;
                if state.held {
                    state.stage = Stage::Open;
                } else {
                    self.close(socket);
                }
            }
            CREDIT if bytes.len() == 2 => {
                let credit = usize::from(u16::from_le_bytes([bytes[0], bytes[1]]));
                state.credit = (state.credit + credit).min(WINDOW);
            }
            BYTES if matches!(state.stage, Stage::Open | Stage::Waiting(_)) => {
                let buffer = incoming(socket);
                for byte in bytes.iter().take(WINDOW - state.length) {
                    buffer[(state.start + state.length) % WINDOW] = *byte;
                    state.length += 1;
                }
            }
            _ => {}
        }
    }

    fn ready(&self) -> (u64, u64) {
        let mut readable = 0;
        let mut waiting = 0;
        for (index, socket) in self.sockets.iter().enumerate() {
            if socket.held && (socket.length > 0 || socket.over) {
                readable |= 1 << index;
            }
            if let Stage::Waiting(port) = socket.stage {
                for (listener, wanted) in self.listeners.iter().enumerate() {
                    if *wanted == port {
                        waiting |= 1 << listener;
                    }
                }
            }
        }
        (readable, waiting)
    }

    fn held(&self, socket: u64) -> Option<usize> {
        let socket = usize::try_from(socket).ok()?;
        self.sockets
            .get(socket)
            .is_some_and(|state| state.held)
            .then_some(socket)
    }

    fn receive(&mut self, socket: usize, most: usize) -> [u64; 4] {
        let state = &mut self.sockets[socket];
        let count = state.length.min(most);
        let buffer = incoming(socket);
        for offset in 0..count {
            let byte = buffer[(state.start + offset) % WINDOW];
            // Safety: the shared pages are mapped here and `most` fits them.
            unsafe { ((NET_IN + offset) as *mut u8).write_volatile(byte) };
        }
        state.start = (state.start + count) % WINDOW;
        state.length -= count;
        state.owed += count;
        let ended = state.over && state.length == 0;
        let owed = state.owed;
        if !state.over
            && owed >= WINDOW / 4
            && self.send(CREDIT, socket, &(owed as u16).to_le_bytes())
        {
            self.sockets[socket].owed = 0;
        }
        [count as u64, u64::from(ended), 0, 0]
    }

    fn send_data(&mut self, socket: usize, length: usize) -> u64 {
        if self.sockets[socket].over {
            return net::NONE;
        }
        let mut taken = 0;
        while taken < length {
            let count = (length - taken).min(FRAME).min(self.sockets[socket].credit);
            let mut bytes = [0; FRAME];
            // Safety: the shared pages are mapped here; `length` fits them.
            unsafe {
                ptr::copy_nonoverlapping((NET_OUT + taken) as *const u8, bytes.as_mut_ptr(), count);
            }
            if count == 0 || !self.send(BYTES, socket, &bytes[..count]) {
                break;
            }
            self.sockets[socket].credit -= count;
            taken += count;
        }
        taken as u64
    }

    fn resolve(&mut self, length: usize) -> [u64; 4] {
        let length = length.min(255);
        let mut name = [0; 255];
        // Safety: the shared page is mapped here.
        unsafe { ptr::copy_nonoverlapping(NET_OUT as *const u8, name.as_mut_ptr(), length) };
        if self.name_length != length || self.name[..length] != name[..length] {
            self.name = name;
            self.name_length = length;
            self.found = None;
            self.send(QUERY, 0, &name[..length]);
        }
        match self.found {
            None => [net::RESOLVING, 0, 0, 0],
            Some(address) => {
                self.name_length = 0;
                match address {
                    0 => [net::FAILED, 0, 0, 0],
                    address => [net::RESOLVED, u64::from(address), 0, 0],
                }
            }
        }
    }

    fn serve(&mut self, operation: u64, words: [u64; 4]) -> [u64; 4] {
        const NOTHING: [u64; 4] = [net::NONE, 0, 0, 0];
        match operation {
            net::RESET => {
                self.sockets = [FREE; net::SOCKETS];
                self.listeners = [0; net::LISTENERS];
                self.send(RESET, 0, &[]);
                [0; 4]
            }
            net::LISTEN => {
                let port = words[0] as u16;
                let free = self.listeners.iter().position(|taken| *taken == 0);
                let (Some(listener), false) = (free, port == 0 || self.listeners.contains(&port))
                else {
                    return NOTHING;
                };
                self.listeners[listener] = port;
                self.send(LISTEN, 0, &port.to_le_bytes());
                [listener as u64, 0, 0, 0]
            }
            net::UNLISTEN => {
                if let Some(port) = self.listeners.get_mut(words[0] as usize) {
                    let old = core::mem::take(port);
                    self.send(UNLISTEN, 0, &old.to_le_bytes());
                }
                [0; 4]
            }
            net::ACCEPT => {
                let Some(port) = self.listeners.get(words[0] as usize).copied() else {
                    return NOTHING;
                };
                let arrived = self
                    .sockets
                    .iter()
                    .position(|socket| port != 0 && socket.stage == Stage::Waiting(port));
                let Some(socket) = arrived else {
                    return NOTHING;
                };
                self.sockets[socket].stage = Stage::Open;
                self.sockets[socket].held = true;
                [socket as u64, RELAY, 0, 0]
            }
            net::CONNECT => {
                let free = self.sockets[..OURS]
                    .iter()
                    .position(|socket| socket.stage == Stage::Free);
                let Some(socket) = free else {
                    return NOTHING;
                };
                let address = (words[0] as u32).to_be_bytes();
                let port = (words[1] as u16).to_le_bytes();
                let wanted = [
                    address[0], address[1], address[2], address[3], port[0], port[1],
                ];
                if !self.send(CONNECT, socket, &wanted) {
                    return NOTHING;
                }
                self.sockets[socket] = FREE;
                self.sockets[socket].stage = Stage::Connecting;
                self.sockets[socket].held = true;
                [socket as u64, 0, 0, 0]
            }
            net::STATE => {
                let state = match self.held(words[0]) {
                    None => net::CLOSED,
                    Some(socket) if self.sockets[socket].over => net::CLOSED,
                    Some(socket) if self.sockets[socket].stage == Stage::Connecting => {
                        net::CONNECTING
                    }
                    Some(_) => net::OPEN,
                };
                [state, 0, 0, 0]
            }
            net::RECEIVE => match self.held(words[0]) {
                Some(socket) => self.receive(socket, (words[1] as usize).min(NET_BYTES)),
                None => [0, 1, 0, 0],
            },
            net::SEND => match self.held(words[0]) {
                Some(socket) => {
                    let length = (words[1] as usize).min(NET_BYTES);
                    [self.send_data(socket, length), 0, 0, 0]
                }
                None => NOTHING,
            },
            net::CLOSE => {
                if let Some(socket) = self.held(words[0]) {
                    self.close(socket);
                }
                [0; 4]
            }
            net::READY => {
                let (sockets, listeners) = self.ready();
                [sockets, listeners, 0, 0]
            }
            net::STATUS => {
                let seconds = match self.epoch_at_zero {
                    0 => 0,
                    start => start + sys::microseconds() / 1_000_000,
                };
                [RELAY, RELAY, seconds, 0]
            }
            net::RESOLVE => self.resolve(words[0] as usize),
            _ => NOTHING,
        }
    }
}

fn link() -> &'static mut Link {
    // Safety: one thread; each entry point takes it once.
    unsafe { &mut *LINK.0.get() }
}

#[no_mangle]
pub extern "C" fn init() {
    link().listen_for_relay();
}

#[no_mangle]
pub extern "C" fn notified(channel: Channel) {
    let link = link();
    link.take_input();
    link.pump();
    for socket in 0..net::SOCKETS {
        link.settle(socket);
    }
    if channel == UART {
        sys::irq_ack(UART);
    }
    if (channel == UART || channel == CLOCK) && link.ready() != (0, 0) {
        // Safety: a channel of this domain.
        unsafe { notify(WORLD) };
    }
}

#[no_mangle]
pub extern "C" fn protected(_channel: Channel, info: MessageInfo) -> MessageInfo {
    // Safety: one thread, inside a protected entry point.
    unsafe {
        let words = arguments(info);
        answer(link().serve(info.label(), words))
    }
}
