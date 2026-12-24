//! What the domains say to each other: a call is an operation in the
//! message label and up to four words; bytes travel in the shared pages of
//! `layout`. A server checks every number a caller sends.

use agel_microkit::microkit::{protected_call, Channel, MessageInfo};

/// The world's channels.
pub mod world {
    use super::Channel;
    pub const CONSOLE: Channel = 0;
    pub const DISK: Channel = 1;
    pub const NET: Channel = 2;
}

/// The keeper's channels.
pub mod keeper {
    use super::Channel;
    pub const CONSOLE: Channel = 0;
    pub const CLOCK: Channel = 1;
}

/// The world as the keeper's child.
pub const WORLD_CHILD: u32 = 1;

pub mod console {
    /// The label is the number of bytes to print from the caller's page.
    /// The input ring's two counters, each a `u32`: bytes ever written, by
    /// the console, and bytes ever read, by the world; then the bytes.
    pub const WRITTEN: usize = 0;
    pub const READ: usize = 4;
    pub const BYTES: usize = 8;
    pub const RING: usize = 2048;
}

pub mod disk {
    pub const READ: u64 = 1;
    pub const WRITE: u64 = 2;
    pub const FLUSH: u64 = 3;
    /// The sectors of the store's region.
    pub const SIZE: u64 = 4;

    pub const OK: u64 = 0;
    pub const ABSENT: u64 = 1;
    pub const BUSY: u64 = 2;
    pub const DEVICE_ERROR: u64 = 3;
    pub const TIMEOUT: u64 = 4;
    pub const OUT_OF_RANGE: u64 = 5;
    pub const REFUSED: u64 = 6;
}

pub mod net {
    /// (port) -> (listener) or NONE.
    pub const LISTEN: u64 = 1;
    /// (listener) -> (socket, peer address) or NONE.
    pub const ACCEPT: u64 = 2;
    /// (address, port) -> (socket) or NONE.
    pub const CONNECT: u64 = 3;
    /// (socket) -> (state).
    pub const STATE: u64 = 4;
    /// (socket, most) -> (bytes in NET_IN, 1 when the peer has closed and
    /// all it sent has been read).
    pub const RECEIVE: u64 = 5;
    /// (socket, bytes in NET_OUT) -> (bytes taken).
    pub const SEND: u64 = 6;
    /// (socket).
    pub const CLOSE: u64 = 7;
    /// () -> (sockets to read, listeners to accept from), a bit each.
    pub const READY: u64 = 8;
    /// () -> (this machine's address, gateway, seconds since 1970 or 0).
    pub const STATUS: u64 = 9;
    /// (bytes of a name in NET_OUT) -> (RESOLVING, 0), (RESOLVED, address)
    /// or (FAILED, 0). Asked again until it is not RESOLVING.
    pub const RESOLVE: u64 = 10;
    /// (listener).
    pub const UNLISTEN: u64 = 11;
    /// Close everything: what a world that has just started asks first.
    pub const RESET: u64 = 12;

    pub const NONE: u64 = u64::MAX;

    pub const CONNECTING: u64 = 0;
    pub const OPEN: u64 = 1;
    pub const CLOSED: u64 = 2;

    pub const RESOLVING: u64 = 0;
    pub const RESOLVED: u64 = 1;
    pub const FAILED: u64 = 2;

    pub const SOCKETS: usize = 48;
    pub const LISTENERS: usize = 4;
}

/// What the keeper tells the world: why it is being started, and what time
/// it is.
pub mod note {
    /// Words of the note page.
    pub const RESTARTS: usize = 0;
    pub const REASON: usize = 1;
    pub const ADDRESS: usize = 2;
    pub const PROGRAM: usize = 3;
    /// Seconds since 1970, or 0 when the machine has no clock that knows.
    pub const EPOCH: usize = 4;

    pub const FIRST_START: u64 = 0;
    pub const FAULT: u64 = 1;
    pub const PANIC: u64 = 2;
    pub const SILENCE: u64 = 3;
}

/// Where the world writes when it panics, so its parent can tell a panic
/// from any other fault.
pub const PANIC_ADDRESS: u64 = 0xdead_0000;

/// Call the server on `channel`.
///
/// # Safety
/// `channel` must be a protected-procedure end of this domain.
pub unsafe fn call(channel: Channel, operation: u64, arguments: [u64; 4]) -> [u64; 4] {
    unsafe { protected_call(channel, MessageInfo::new(operation, 4), arguments).1 }
}

/// Answer a call with `words`.
///
/// # Safety
/// Only inside a `protected` entry point.
#[must_use]
pub unsafe fn answer(words: [u64; 4]) -> MessageInfo {
    for (index, word) in words.into_iter().enumerate() {
        unsafe { agel_microkit::microkit::set_message_register(index, word) };
    }
    MessageInfo::new(0, 4)
}

/// The words of the call being served.
///
/// # Safety
/// Only inside a `protected` entry point.
#[must_use]
pub unsafe fn arguments(info: MessageInfo) -> [u64; 4] {
    let mut words = [0; 4];
    for (index, word) in words.iter_mut().enumerate() {
        if index < usize::from(info.count()) {
            *word = unsafe { agel_microkit::microkit::message_register(index) };
        }
    }
    words
}
