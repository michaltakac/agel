//! The console domain: it holds the UART. The world and the keeper ask it
//! to print bytes from their own pages; what is typed goes into a ring the
//! world reads.
#![no_std]
#![no_main]

use core::sync::atomic::{fence, Ordering};

use agel_microkit::microkit::{notify, Channel, MessageInfo};
use agel_os::layout::{CONSOLE_IN, CONSOLE_OUT, CONSOLE_OUT_BYTES, KEEPER_OUT, KEEPER_OUT_BYTES};
use agel_os::protocol::console;
use agel_os::sys;

agel_os::stop_on_panic!();

const WORLD: Channel = 0;
const KEEPER: Channel = 1;
const UART: Channel = 2;

#[cfg(feature = "board-virt")]
mod uart {
    //! A PL011.
    use agel_os::layout::DEVICE;
    use agel_os::sys::{read, write};

    const DATA: usize = 0x00;
    const FLAGS: usize = 0x18;
    const LINE: usize = 0x2c;
    const CONTROL: usize = 0x30;
    const MASK: usize = 0x38;
    const CLEAR: usize = 0x44;
    const RECEIVE_AND_TIMEOUT: u32 = (1 << 4) | (1 << 6);

    pub unsafe fn start() {
        unsafe {
            write(DEVICE, LINE, 0x70);
            write(DEVICE, CONTROL, 0x301);
            write(DEVICE, MASK, RECEIVE_AND_TIMEOUT);
        }
    }

    pub unsafe fn put(byte: u8) {
        unsafe {
            while read(DEVICE, FLAGS) & (1 << 5) != 0 {}
            write(DEVICE, DATA, u32::from(byte));
        }
    }

    pub unsafe fn take() -> Option<u8> {
        unsafe {
            if read(DEVICE, FLAGS) & (1 << 4) != 0 {
                write(DEVICE, CLEAR, RECEIVE_AND_TIMEOUT);
                return None;
            }
            Some(read(DEVICE, DATA) as u8)
        }
    }
}

#[cfg(feature = "board-raspi4")]
mod uart {
    //! The mini UART, on pins 8 and 10 of the header, which the firmware
    //! sets up (`enable_uart=1`) and the Microkit loader also prints on.
    use agel_os::layout::DEVICE;
    use agel_os::sys::{read, write};

    const DATA: usize = 0x40;
    const INTERRUPTS: usize = 0x44;
    const LINE_STATUS: usize = 0x54;

    pub unsafe fn start() {
        unsafe { write(DEVICE, INTERRUPTS, 1) };
    }

    pub unsafe fn put(byte: u8) {
        unsafe {
            while read(DEVICE, LINE_STATUS) & (1 << 5) == 0 {}
            write(DEVICE, DATA, u32::from(byte));
        }
    }

    pub unsafe fn take() -> Option<u8> {
        unsafe { (read(DEVICE, LINE_STATUS) & 1 != 0).then(|| read(DEVICE, DATA) as u8) }
    }
}

#[no_mangle]
pub extern "C" fn init() {
    // Safety: the UART is this domain's.
    unsafe { uart::start() };
}

#[no_mangle]
pub extern "C" fn notified(channel: Channel) {
    if channel != UART {
        return;
    }
    let written = (CONSOLE_IN + console::WRITTEN) as *mut u32;
    let taken = (CONSOLE_IN + console::READ) as *const u32;
    // Safety: the UART and the ring are mapped here; the world only moves
    // its own counter, which is reduced, not believed.
    unsafe {
        while let Some(byte) = uart::take() {
            let at = written.read_volatile();
            if at.wrapping_sub(taken.read_volatile()) as usize >= console::RING {
                continue;
            }
            ((CONSOLE_IN + console::BYTES + at as usize % console::RING) as *mut u8)
                .write_volatile(byte);
            fence(Ordering::SeqCst);
            written.write_volatile(at.wrapping_add(1));
        }
        sys::irq_ack(UART);
        notify(WORLD);
    }
}

#[no_mangle]
pub extern "C" fn protected(channel: Channel, info: MessageInfo) -> MessageInfo {
    let (page, room) = match channel {
        WORLD => (CONSOLE_OUT, CONSOLE_OUT_BYTES),
        KEEPER => (KEEPER_OUT, KEEPER_OUT_BYTES),
        _ => return MessageInfo::new(0, 0),
    };
    for offset in 0..(info.label() as usize).min(room) {
        // Safety: inside the caller's page, mapped readable here.
        unsafe { uart::put(((page + offset) as *const u8).read_volatile()) };
    }
    MessageInfo::new(0, 0)
}
