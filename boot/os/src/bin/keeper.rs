//! The keeper: the world's parent. It runs no Agel. When the world faults,
//! panics, or asks for nothing for `SILENCE_SECONDS`, the keeper leaves it
//! a note saying why and starts it again from its entry point. What the
//! world then does about it (go on, go back to the last good core, or back
//! to the seed) is written in `world.rs`; that it gets to do it is this
//! domain's work, and the world holds nothing that could stop it.
#![no_std]
#![no_main]

use core::cell::UnsafeCell;
use core::fmt::Write as _;

use agel_microkit::microkit::{message_register, Channel, Child, MessageInfo};
use agel_microkit::serial::Writer;
use agel_os::layout::{KEEPER_OUT, NOTE, PULSE, WORLD_STACK, WORLD_STACK_BYTES};
use agel_os::protocol::{keeper, note, PANIC_ADDRESS, WORLD_CHILD};
use agel_os::sys;

agel_os::stop_on_panic!();

const SILENCE_SECONDS: u64 = 600;

struct Watch {
    restarts: u64,
    entry: u64,
    pulse: u64,
    moved: u64,
}

struct Shared(UnsafeCell<Watch>);
// Safety: a protection domain is one thread.
unsafe impl Sync for Shared {}
static WATCH: Shared = Shared(UnsafeCell::new(Watch {
    restarts: 0,
    entry: 0,
    pulse: 0,
    moved: 0,
}));

fn start_again(watch: &mut Watch, reason: u64, address: u64, program: u64) {
    watch.restarts += 1;
    // Safety: the note page and the channel are this domain's.
    unsafe {
        for (word, value) in [
            (note::RESTARTS, watch.restarts),
            (note::REASON, reason),
            (note::ADDRESS, address),
            (note::PROGRAM, program),
        ] {
            (NOTE as *mut u64).add(word).write_volatile(value);
        }
        let mut out = Writer::new(KEEPER_OUT, keeper::CONSOLE);
        let what = match reason {
            note::PANIC => "panicked",
            note::SILENCE => "stopped answering",
            _ => "faulted",
        };
        let _ = writeln!(
            out,
            "\nkeeper: the world {what} (address {address:#x}, program {program:#x}); restart {}",
            watch.restarts
        );
        if watch.entry == 0 {
            let _ = writeln!(
                out,
                "keeper: it never got as far as running; it stays stopped"
            );
            return;
        }
        watch.moved = sys::microseconds();
        let stack = (WORLD_STACK + WORLD_STACK_BYTES) as u64;
        if !sys::restart(WORLD_CHILD, watch.entry, stack) {
            let _ = writeln!(out, "keeper: the kernel refused to restart it");
        }
    }
}

#[no_mangle]
pub extern "C" fn init() {}

#[no_mangle]
pub extern "C" fn notified(channel: Channel) {
    if channel != keeper::CLOCK {
        return;
    }
    // Safety: one thread; the pulse page is mapped readable here.
    let (watch, pulse, entry) = unsafe {
        let page = PULSE as *const u64;
        (
            &mut *WATCH.0.get(),
            page.read_volatile(),
            page.add(1).read_volatile(),
        )
    };
    #[cfg(feature = "board-virt")]
    // Safety: a PL031's count of seconds, and this domain's note page.
    unsafe {
        let seconds = sys::read(agel_os::layout::CALENDAR, 0);
        (NOTE as *mut u64)
            .add(note::EPOCH)
            .write_volatile(u64::from(seconds));
    }
    let now = sys::microseconds();
    if watch.entry == 0 && entry != 0 {
        // Taken once, at the first start: a world that has gone wrong
        // cannot move where it is restarted.
        watch.entry = entry;
        watch.moved = now;
    }
    if pulse != watch.pulse {
        watch.pulse = pulse;
        watch.moved = now;
    } else if watch.entry != 0 && now - watch.moved > SILENCE_SECONDS * 1_000_000 {
        start_again(watch, note::SILENCE, 0, 0);
    }
}

/// seL4 delivers the world's faults here because this domain is its parent.
/// No reply is sent: the restart replaces the faulted context.
#[no_mangle]
pub extern "C" fn fault(_child: Child, _info: MessageInfo, _reply: *mut MessageInfo) -> i8 {
    // Safety: inside a fault entry point, on one thread. A VM fault carries
    // the program counter and the address, in that order.
    let (program, address, watch) = unsafe {
        (
            message_register(0),
            message_register(1),
            &mut *WATCH.0.get(),
        )
    };
    let reason = if address == PANIC_ADDRESS {
        note::PANIC
    } else {
        note::FAULT
    };
    start_again(watch, reason, address, program);
    0
}
