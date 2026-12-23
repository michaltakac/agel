//! Where each shared region is mapped, in every domain that maps it. Must
//! match `systems/*.system`.

/// The device registers of the domain that holds a device.
pub const DEVICE: usize = 0x0200_0000;
/// The battery-backed clock, in the keeper, on a machine that has one.
pub const CALENDAR: usize = 0x0202_0000;
/// The disk domain's second controller on a Raspberry Pi.
pub const DEVICE_ALTERNATE: usize = 0x0201_0000;

pub const CONSOLE_OUT: usize = 0x0300_0000;
pub const CONSOLE_OUT_BYTES: usize = 0x1_0000;
pub const CONSOLE_IN: usize = 0x0302_0000;
pub const KEEPER_OUT: usize = 0x0303_0000;
pub const KEEPER_OUT_BYTES: usize = 0x1000;

pub const DISK_DATA: usize = 0x0310_0000;
pub const DISK_DATA_BYTES: usize = 0x1_0000;

pub const NET_OUT: usize = 0x0320_0000;
pub const NET_IN: usize = 0x0322_0000;
pub const NET_BYTES: usize = 0x1_0000;

/// Written by the keeper, read by the world: why it was restarted.
pub const NOTE: usize = 0x0330_0000;
/// Written by the world, read by the keeper: a count that moves whenever
/// the world asks for something, which is how the keeper knows it lives.
pub const PULSE: usize = 0x0331_0000;

/// Memory a device reads and writes.
pub const DMA: usize = 0x0400_0000;

pub const WORLD_HEAP: usize = 0x10_0000_0000;
pub const WORLD_HEAP_BYTES: usize = 0x2800_0000;
pub const WORLD_STACK: usize = 0x20_0000_0000;
pub const WORLD_STACK_BYTES: usize = 0x1800_0000;
