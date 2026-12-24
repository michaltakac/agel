//! Agel OS on an unmodified seL4 kernel.
//!
//! Six protection domains, each holding exactly what `systems/*.system`
//! gives it:
//!
//! - `clock` holds the timer and wakes the others;
//! - `console` holds the UART;
//! - `disk` holds the block device, and refuses writes outside the part of
//!   the store that may change;
//! - `net` holds the network device and the TCP/IP stack, or the serial link
//!   that stands in for one;
//! - `world` holds no device at all: it runs Agel, and in it UltimateAgel;
//! - `keeper` is the world's parent: it runs no Agel, and restarts the world
//!   when it faults or stops answering.
//!
//! Everything here is unprivileged.
#![no_std]

#[cfg(all(feature = "board-virt", feature = "board-raspi4"))]
compile_error!("choose one board");

pub mod layout;
pub mod protocol;
pub mod sys;

#[cfg(feature = "board-raspi4")]
pub mod sdhci;
#[cfg(feature = "board-virt")]
pub mod virtio;

/// What every domain but the world does with a panic: stop, so its callers
/// block and the keeper notices.
#[macro_export]
macro_rules! stop_on_panic {
    () => {
        #[panic_handler]
        fn panic(_info: &core::panic::PanicInfo<'_>) -> ! {
            loop {
                // Safety: waits for an event; touches nothing.
                unsafe { core::arch::asm!("wfe", options(nomem, nostack)) };
            }
        }
    };
}
