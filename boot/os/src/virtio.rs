//! Modern virtio devices over MMIO, as QEMU's `virt` machine presents them:
//! the split queue both drivers use, and the block driver.

use core::ptr;
use core::sync::atomic::{fence, Ordering};

use crate::protocol::disk;
use crate::sys::{read, write};

const MAGIC: usize = 0x000;
const VERSION: usize = 0x004;
const DEVICE_ID: usize = 0x008;
const DEVICE_FEATURES: usize = 0x010;
const DEVICE_FEATURES_SEL: usize = 0x014;
const DRIVER_FEATURES: usize = 0x020;
const DRIVER_FEATURES_SEL: usize = 0x024;
const QUEUE_SEL: usize = 0x030;
const QUEUE_NUM_MAX: usize = 0x034;
const QUEUE_NUM: usize = 0x038;
const QUEUE_READY: usize = 0x044;
const QUEUE_NOTIFY: usize = 0x050;
const INTERRUPT_STATUS: usize = 0x060;
const INTERRUPT_ACK: usize = 0x064;
const STATUS: usize = 0x070;
const QUEUE_DESC: usize = 0x080;
const QUEUE_DRIVER: usize = 0x090;
const QUEUE_DEVICE: usize = 0x0a0;
pub const CONFIG: usize = 0x100;

const ACKNOWLEDGE: u32 = 1;
const DRIVER: u32 = 2;
const DRIVER_OK: u32 = 4;
const FEATURES_OK: u32 = 8;
/// Bit 32: the device follows the modern specification.
const VERSION_1: u64 = 1 << 32;

pub const NETWORK: u32 = 1;
pub const BLOCK: u32 = 2;

pub const NEXT: u16 = 1;
/// The device writes this buffer.
pub const WRITE: u16 = 2;

/// Accept the device of kind `id` with those of `wanted` it offers. The
/// features agreed on.
///
/// # Safety
/// `base` must be a mapped virtio transport.
pub unsafe fn negotiate(base: usize, id: u32, wanted: u64) -> Option<u64> {
    unsafe {
        if read(base, MAGIC) != 0x7472_6976
            || read(base, VERSION) != 2
            || read(base, DEVICE_ID) != id
        {
            return None;
        }
        write(base, STATUS, 0);
        write(base, STATUS, ACKNOWLEDGE);
        write(base, STATUS, ACKNOWLEDGE | DRIVER);
        write(base, DEVICE_FEATURES_SEL, 0);
        let low = read(base, DEVICE_FEATURES);
        write(base, DEVICE_FEATURES_SEL, 1);
        let offered = u64::from(low) | (u64::from(read(base, DEVICE_FEATURES)) << 32);
        if offered & VERSION_1 == 0 {
            return None;
        }
        let agreed = offered & (wanted | VERSION_1);
        write(base, DRIVER_FEATURES_SEL, 0);
        write(base, DRIVER_FEATURES, agreed as u32);
        write(base, DRIVER_FEATURES_SEL, 1);
        write(base, DRIVER_FEATURES, (agreed >> 32) as u32);
        write(base, STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK);
        (read(base, STATUS) & FEATURES_OK != 0).then_some(agreed)
    }
}

/// Tell the device its queues are ready.
///
/// # Safety
/// As `negotiate`, after it.
pub unsafe fn start(base: usize) {
    unsafe {
        write(base, STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK | DRIVER_OK);
    }
}

/// Acknowledge the device's interrupt.
///
/// # Safety
/// As `negotiate`.
pub unsafe fn acknowledge(base: usize) {
    unsafe {
        let pending = read(base, INTERRUPT_STATUS);
        write(base, INTERRUPT_ACK, pending);
    }
}

/// A split queue of `SIZE` descriptors in DMA memory.
pub struct Queue<const SIZE: usize> {
    base: usize,
    index: u32,
    memory: usize,
    seen: u16,
}

impl<const SIZE: usize> Queue<SIZE> {
    const AVAILABLE: usize = SIZE * 16;
    const USED: usize = (Self::AVAILABLE + 6 + SIZE * 2).next_multiple_of(4);
    /// The DMA memory a queue takes.
    pub const BYTES: usize = (Self::USED + 6 + SIZE * 8).next_multiple_of(4096);

    /// Give the device queue `index` in the `BYTES` at `memory`, whose
    /// physical address is `physical`.
    ///
    /// # Safety
    /// `memory` must be zeroed, mapped, and this queue's alone.
    pub unsafe fn new(base: usize, index: u32, memory: usize, physical: u64) -> Option<Self> {
        unsafe {
            write(base, QUEUE_SEL, index);
            if (read(base, QUEUE_NUM_MAX) as usize) < SIZE {
                return None;
            }
            write(base, QUEUE_NUM, SIZE as u32);
            for (register, offset) in [
                (QUEUE_DESC, 0),
                (QUEUE_DRIVER, Self::AVAILABLE),
                (QUEUE_DEVICE, Self::USED),
            ] {
                let address = physical + offset as u64;
                write(base, register, address as u32);
                write(base, register + 4, (address >> 32) as u32);
            }
            write(base, QUEUE_READY, 1);
        }
        Some(Self {
            base,
            index,
            memory,
            seen: 0,
        })
    }

    pub fn describe(&mut self, at: usize, address: u64, length: u32, flags: u16, next: u16) {
        let entry = self.memory + (at % SIZE) * 16;
        // Safety: inside this queue's memory.
        unsafe {
            (entry as *mut u64).write_volatile(address);
            ((entry + 8) as *mut u32).write_volatile(length);
            ((entry + 12) as *mut u16).write_volatile(flags);
            ((entry + 14) as *mut u16).write_volatile(next);
        }
    }

    /// Offer the chain that starts at descriptor `at`.
    pub fn offer(&mut self, at: usize) {
        let ring = self.memory + Self::AVAILABLE;
        // Safety: inside this queue's memory.
        unsafe {
            let index = ((ring + 2) as *const u16).read_volatile();
            ((ring + 4 + usize::from(index) % SIZE * 2) as *mut u16).write_volatile(at as u16);
            fence(Ordering::SeqCst);
            ((ring + 2) as *mut u16).write_volatile(index.wrapping_add(1));
        }
        fence(Ordering::SeqCst);
        crate::sys::barrier();
        // Safety: the transport this queue belongs to.
        unsafe { write(self.base, QUEUE_NOTIFY, self.index) };
    }

    /// A chain the device has finished with: its first descriptor and the
    /// bytes it wrote.
    pub fn finished(&mut self) -> Option<(usize, usize)> {
        fence(Ordering::SeqCst);
        let ring = self.memory + Self::USED;
        // Safety: inside this queue's memory.
        unsafe {
            if ((ring + 2) as *const u16).read_volatile() == self.seen {
                return None;
            }
            let entry = ring + 4 + usize::from(self.seen) % SIZE * 8;
            self.seen = self.seen.wrapping_add(1);
            Some((
                (entry as *const u32).read_volatile() as usize % SIZE,
                ((entry + 4) as *const u32).read_volatile() as usize,
            ))
        }
    }
}

const QUEUE: usize = 4;
const HEADER: usize = 0x1000;
const DONE: usize = 0x1010;
const DATA: usize = 0x2000;
const FLUSH_FEATURE: u64 = 1 << 9;
const POLLS: usize = 400_000_000;

/// The virtio block device.
pub struct Block {
    queue: Queue<QUEUE>,
    memory: usize,
    physical: u64,
    sectors: u64,
    flushes: bool,
}

impl Block {
    /// # Safety
    /// `base` must be the transport's registers and `memory` zeroed DMA
    /// memory at `physical`, both this domain's alone.
    pub unsafe fn new(base: usize, memory: usize, physical: u64) -> Result<Self, u64> {
        unsafe {
            let agreed = negotiate(base, BLOCK, FLUSH_FEATURE).ok_or(disk::ABSENT)?;
            let queue = Queue::new(base, 0, memory, physical).ok_or(disk::DEVICE_ERROR)?;
            start(base);
            Ok(Self {
                queue,
                memory,
                physical,
                sectors: u64::from(read(base, CONFIG)) | (u64::from(read(base, CONFIG + 4)) << 32),
                flushes: agreed & FLUSH_FEATURE != 0,
            })
        }
    }

    #[must_use]
    pub fn sectors(&self) -> u64 {
        self.sectors
    }

    fn request(&mut self, kind: u32, sector: u64, data: usize, device_writes: bool) -> u64 {
        // Safety: inside this driver's DMA memory.
        unsafe {
            let header = self.memory + HEADER;
            (header as *mut u32).write_volatile(kind);
            ((header + 4) as *mut u32).write_volatile(0);
            ((header + 8) as *mut u64).write_volatile(sector);
            ((self.memory + DONE) as *mut u8).write_volatile(0xff);
        }
        let done = if data == 0 { 1 } else { 2 };
        self.queue
            .describe(0, self.physical + HEADER as u64, 16, NEXT, 1);
        if data != 0 {
            let flags = NEXT | if device_writes { WRITE } else { 0 };
            self.queue
                .describe(1, self.physical + DATA as u64, data as u32, flags, 2);
        }
        self.queue
            .describe(done, self.physical + DONE as u64, 1, WRITE, 0);
        self.queue.offer(0);
        for _ in 0..POLLS {
            if self.queue.finished().is_some() {
                // Safety: as above.
                let status = unsafe { ((self.memory + DONE) as *const u8).read_volatile() };
                return if status == 0 {
                    disk::OK
                } else {
                    disk::DEVICE_ERROR
                };
            }
            core::hint::spin_loop();
        }
        disk::TIMEOUT
    }

    pub fn read(&mut self, sector: u64, into: &mut [u8]) -> u64 {
        let status = self.request(0, sector, into.len(), true);
        // Safety: the device wrote this much of the data area.
        unsafe {
            ptr::copy_nonoverlapping(
                (self.memory + DATA) as *const u8,
                into.as_mut_ptr(),
                into.len(),
            );
        }
        status
    }

    pub fn write(&mut self, sector: u64, from: &[u8]) -> u64 {
        // Safety: the data area holds the largest request.
        unsafe {
            ptr::copy_nonoverlapping(from.as_ptr(), (self.memory + DATA) as *mut u8, from.len());
        }
        self.request(1, sector, from.len(), false)
    }

    pub fn flush(&mut self) -> u64 {
        if self.flushes {
            self.request(4, 0, 0, false)
        } else {
            disk::OK
        }
    }
}
