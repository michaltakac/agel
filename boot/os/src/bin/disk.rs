//! The disk domain: it holds the block device, finds the store's partition,
//! and moves sectors for the world. A write outside the two halves of the
//! store is refused here, so nothing the world does can change the seed it
//! would be rebuilt from, the superblock, or the boot files beside them.
#![no_std]
#![no_main]

use core::alloc::{GlobalAlloc, Layout as Shape};
use core::cell::UnsafeCell;

use agel_microkit::microkit::{Channel, MessageInfo};
use agel_os::layout::{DISK_DATA, DISK_DATA_BYTES};
use agel_os::protocol::{answer, arguments, disk};
use agel_store::{partition, Layout, SECTOR};

agel_os::stop_on_panic!();

/// The store's layout code comes from a crate that can allocate; what this
/// domain uses of it does not, and it has no heap.
struct NoHeap;

// Safety: gives out no memory.
unsafe impl GlobalAlloc for NoHeap {
    unsafe fn alloc(&self, _shape: Shape) -> *mut u8 {
        core::ptr::null_mut()
    }
    unsafe fn dealloc(&self, _at: *mut u8, _shape: Shape) {}
}

#[global_allocator]
static HEAP: NoHeap = NoHeap;

#[cfg(feature = "board-virt")]
type Device = agel_os::virtio::Block;
#[cfg(feature = "board-raspi4")]
type Device = agel_os::sdhci::Sd;

/// Patched by the Microkit tool with the DMA region's physical address.
#[cfg(feature = "board-virt")]
#[no_mangle]
#[link_section = ".data"]
static mut dma_physical: u64 = 0;

fn open_device() -> Result<Device, u64> {
    // Safety: the device and DMA regions are this domain's alone.
    #[cfg(feature = "board-virt")]
    unsafe {
        Device::new(
            agel_os::layout::DEVICE,
            agel_os::layout::DMA,
            (&raw const dma_physical).read_volatile(),
        )
    }
    #[cfg(feature = "board-raspi4")]
    unsafe {
        Device::new(&[agel_os::layout::DEVICE, agel_os::layout::DEVICE_ALTERNATE])
    }
}

struct State {
    device: Result<Device, u64>,
    base: u64,
    sectors: u64,
    layout: Option<Layout>,
}

struct Shared(UnsafeCell<State>);
// Safety: a protection domain is one thread.
unsafe impl Sync for Shared {}
static STATE: Shared = Shared(UnsafeCell::new(State {
    device: Err(disk::ABSENT),
    base: 0,
    sectors: 0,
    layout: None,
}));

impl State {
    fn open(&mut self) -> Result<(), u64> {
        let mut device = open_device()?;
        let mut sector = [0; SECTOR];
        let status = device.read(0, &mut sector);
        if status != disk::OK {
            return Err(status);
        }
        (self.base, self.sectors) = partition(&sector).unwrap_or((0, device.sectors()));
        if self.base.saturating_add(self.sectors) > device.sectors() {
            return Err(disk::OUT_OF_RANGE);
        }
        let status = device.read(self.base, &mut sector);
        if status != disk::OK {
            return Err(status);
        }
        self.layout = Layout::decode(&sector);
        self.device = Ok(device);
        Ok(())
    }

    fn serve(&mut self, operation: u64, sector: u64, count: u64) -> u64 {
        let device = match &mut self.device {
            Ok(device) => device,
            Err(status) => return *status,
        };
        if operation == disk::FLUSH {
            return device.flush();
        }
        let bytes = count.saturating_mul(SECTOR as u64);
        if count == 0
            || bytes > DISK_DATA_BYTES as u64
            || !sector
                .checked_add(count)
                .is_some_and(|end| end <= self.sectors)
        {
            return disk::OUT_OF_RANGE;
        }
        // Safety: the shared pages are mapped here and `bytes` fits them.
        let data = unsafe { core::slice::from_raw_parts_mut(DISK_DATA as *mut u8, bytes as usize) };
        match operation {
            disk::READ => device.read(self.base + sector, data),
            disk::WRITE
                if self
                    .layout
                    .is_some_and(|layout| layout.writable(sector, count)) =>
            {
                device.write(self.base + sector, data)
            }
            _ => disk::REFUSED,
        }
    }
}

#[no_mangle]
pub extern "C" fn init() {
    // Safety: one thread.
    let state = unsafe { &mut *STATE.0.get() };
    if let Err(status) = state.open() {
        state.device = Err(status);
    }
}

#[no_mangle]
pub extern "C" fn notified(_channel: Channel) {}

#[no_mangle]
pub extern "C" fn protected(_channel: Channel, info: MessageInfo) -> MessageInfo {
    // Safety: one thread, inside a protected entry point.
    unsafe {
        let state = &mut *STATE.0.get();
        let [sector, count, _, _] = arguments(info);
        if info.label() == disk::SIZE {
            return answer([state.sectors, 0, 0, 0]);
        }
        answer([state.serve(info.label(), sector, count), 0, 0, 0])
    }
}
