//! What these domains need of seL4 beyond `agel_microkit::microkit`.

use core::arch::asm;

use agel_microkit::microkit::{Channel, Child, MessageInfo};

const INPUT_CAP: u64 = 1;
const REPLY_CAP: u64 = 4;
const BASE_IRQ_CAP: u64 = 138;
const BASE_TCB_CAP: u64 = 202;

const SYS_CALL: u64 = -1_i64 as u64;
const SYS_RECV: u64 = -7_i64 as u64;
const SYS_YIELD: u64 = -11_i64 as u64;

/// Invocation labels. They differ between kernel configurations, so
/// `scripts/build-os.sh` reads them from the SDK of the one it links.
const TCB_WRITE_REGISTERS: u64 = number(env!("SEL4_TCB_WRITE_REGISTERS"));
const IRQ_ACK: u64 = number(env!("SEL4_IRQ_ACK"));

const fn number(digits: &str) -> u64 {
    let digits = digits.as_bytes();
    assert!(!digits.is_empty());
    let mut value = 0;
    let mut at = 0;
    while at < digits.len() {
        assert!(digits[at].is_ascii_digit());
        value = value * 10 + (digits[at] - b'0') as u64;
        at += 1;
    }
    value
}

/// Block until some channel notifies this domain; the set of channels that
/// did, as a bit each. Only for a domain that serves no protected procedure
/// and has no children, so nothing else can arrive here.
#[must_use]
pub fn wait() -> u64 {
    let badge: u64;
    // Safety: the system call reads its registers and blocks; the capability
    // slots are the ones `libmicrokit` itself waits on.
    unsafe {
        asm!(
            "svc #0",
            inout("x0") INPUT_CAP => badge,
            out("x1") _,
            out("x2") _,
            out("x3") _,
            out("x4") _,
            out("x5") _,
            inout("x6") REPLY_CAP => _,
            in("x7") SYS_RECV,
            options(nostack),
        );
    }
    badge
}

/// Give up what is left of this period's budget, which on this kernel
/// sleeps until the next period begins.
pub fn sleep_until_next_period() {
    // Safety: a system call that takes no arguments.
    unsafe { asm!("svc #0", in("x7") SYS_YIELD, options(nostack)) };
}

/// Invoke a kernel object: a call whose label names the method.
unsafe fn invoke(cap: u64, info: MessageInfo, arguments: [u64; 4]) -> u64 {
    let outcome: u64;
    unsafe {
        asm!(
            "svc #0",
            inout("x0") cap => _,
            inout("x1") info.raw() => outcome,
            inout("x2") arguments[0] => _,
            inout("x3") arguments[1] => _,
            inout("x4") arguments[2] => _,
            inout("x5") arguments[3] => _,
            in("x6") 0_u64,
            in("x7") SYS_CALL,
            options(nostack),
        );
    }
    outcome >> 12
}

/// Let the interrupt bound to `channel` fire again.
pub fn irq_ack(channel: Channel) {
    // Safety: acknowledging an interrupt this domain does not hold is an
    // error the kernel answers.
    unsafe {
        invoke(
            BASE_IRQ_CAP + u64::from(channel),
            MessageInfo::new(IRQ_ACK, 0),
            [0; 4],
        );
    }
}

/// Start `child` again at `entry` on the stack that ends at `stack`,
/// whatever it was doing. Whether the kernel did it.
#[must_use]
pub fn restart(child: Child, entry: u64, stack: u64) -> bool {
    const RESUME: u64 = 1;
    const REGISTERS: u64 = 2;
    // Safety: writes the child's program counter and stack pointer, the
    // first two registers of its context, through its parent's capability.
    unsafe {
        invoke(
            BASE_TCB_CAP + u64::from(child),
            MessageInfo::new(TCB_WRITE_REGISTERS, 4),
            [RESUME, REGISTERS, entry, stack],
        ) == 0
    }
}

/// The physical counter, which the kernel exports to unprivileged domains.
#[must_use]
pub fn counter() -> u64 {
    let value: u64;
    // Safety: reads a register.
    unsafe { asm!("isb", "mrs {}, cntpct_el0", out(reg) value, options(nomem, nostack)) };
    value
}

/// The counter's ticks per second.
#[must_use]
pub fn frequency() -> u64 {
    let value: u64;
    // Safety: reads a register.
    unsafe { asm!("mrs {}, cntfrq_el0", out(reg) value, options(nomem, nostack)) };
    value.max(1)
}

/// Microseconds since the machine started.
#[must_use]
pub fn microseconds() -> u64 {
    let (count, frequency) = (counter(), frequency());
    count / frequency * 1_000_000 + count % frequency * 1_000_000 / frequency
}

/// Order device memory accesses before with those after.
pub fn barrier() {
    // Safety: a barrier.
    unsafe { asm!("dsb sy", options(nostack)) };
}

/// Read a device register.
///
/// # Safety
/// `base + offset` must be a mapped 32-bit register.
#[must_use]
pub unsafe fn read(base: usize, offset: usize) -> u32 {
    unsafe { ((base + offset) as *const u32).read_volatile() }
}

/// Write a device register.
///
/// # Safety
/// `base + offset` must be a mapped 32-bit register.
pub unsafe fn write(base: usize, offset: usize, value: u32) {
    unsafe { ((base + offset) as *mut u32).write_volatile(value) }
}
