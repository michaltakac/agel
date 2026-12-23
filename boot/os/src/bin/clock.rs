//! The clock domain: it wakes the domains that keep time about a hundred
//! times a second. It holds no timer. The system description gives it a
//! sliver of processor time each period, and yielding what is left of one
//! sleeps until the kernel grants the next, so this domain is the same on
//! every machine seL4 runs on.
#![no_std]
#![no_main]

use agel_microkit::microkit::{notify, Channel};
use agel_os::sys;

agel_os::stop_on_panic!();

const NET: Channel = 0;
const KEEPER: Channel = 1;
const WORLD: Channel = 2;

#[no_mangle]
pub extern "C" fn init() {
    loop {
        for waiter in [NET, KEEPER, WORLD] {
            // Safety: channels of this domain.
            unsafe { notify(waiter) };
        }
        sys::sleep_until_next_period();
    }
}

#[no_mangle]
pub extern "C" fn notified(_channel: Channel) {}
