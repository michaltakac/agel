//! The world: Agel, and in it UltimateAgel, with no device of its own.
//!
//! This domain is the third implementation of the host contract
//! (`docs/host-contract.md`), after `agel-host` and the Nim seed. Files are
//! the store on the disk domain, sockets are the net domain's, the terminal
//! is the console domain's. It runs no processes: the process words answer
//! as they do elsewhere for a program that is not installed.
//!
//! It is also the supervisor of its own core. When the core asks to be
//! swapped (it exits 75), the candidate must pass its self-test in a fresh
//! world; it then runs on trial until it has served for a while, and is
//! rolled back if it stops this domain before that.
#![no_std]
#![no_main]

extern crate alloc;

use alloc::collections::BTreeMap;
use alloc::format;
use alloc::string::{String, ToString};
use alloc::vec::Vec;
use core::alloc::{GlobalAlloc, Layout as Shape};
use core::cell::UnsafeCell;
use core::fmt::{self, Write as _};
use core::ptr;
use core::sync::atomic::{fence, Ordering};

use agel_core::{Budget, EvaluationOptions, HostError, HostWord, TransactionError, Value, World};
use agel_microkit::microkit::{protected_call, Channel, MessageInfo};
use agel_os::layout::{
    CONSOLE_IN, CONSOLE_OUT, CONSOLE_OUT_BYTES, DISK_DATA, DISK_DATA_BYTES, NET_BYTES, NET_IN,
    NET_OUT, NOTE, PULSE, WORLD_HEAP, WORLD_HEAP_BYTES, WORLD_STACK, WORLD_STACK_BYTES,
};
use agel_os::protocol::{call, console, disk, net, note, world as channel, PANIC_ADDRESS};
use agel_os::sys;
use agel_store::{normalize, Disk, Store, StoreError, SECTOR};
use agel_words::{
    agel_print, agel_read, arity, as_int, as_list, as_text, complete_prefix, error, int_to_text,
    list, map, symbol_to_text, take_text, text, text_find, text_join, text_replace_all, text_split,
    text_to_int, text_trim, word,
};

/// Calls nest this deep before the evaluator signals; the stack region is
/// sized for it (`scripts/test-os.py` recurses to the limit).
const CALL_DEPTH: usize = 6000;
const SWAP: i64 = 75;
/// How long a new core serves before it is the good one.
const TRIAL_US: u64 = 20_000_000;

const CORE: &str = "/ultimate";
const GOOD: &str = "/os/good";
const TRIAL: &str = "/os/trial";
const LAST_TIME: &str = "/os/time";

/// No clock that says less is right: the day this was written.
const EARLIEST: u64 = 1_798_000_000;
const CLOCK_WAIT_MS: u64 = 10_000;

// ---- memory

struct Region;

// Safety: hands out the heap region once, front to back.
unsafe impl dlmalloc::Allocator for Region {
    fn alloc(&self, size: usize) -> (*mut u8, usize, u32) {
        // Safety: one thread.
        let used = unsafe { &mut *HEAP.used.get() };
        let size = size.next_multiple_of(4096);
        if *used + size > WORLD_HEAP_BYTES {
            return (ptr::null_mut(), 0, 0);
        }
        let at = WORLD_HEAP + *used;
        *used += size;
        (at as *mut u8, size, 0)
    }
    fn remap(&self, _: *mut u8, _: usize, _: usize, _: bool) -> *mut u8 {
        ptr::null_mut()
    }
    fn free_part(&self, _: *mut u8, _: usize, _: usize) -> bool {
        false
    }
    fn free(&self, _: *mut u8, _: usize) -> bool {
        false
    }
    fn can_release_part(&self, _: u32) -> bool {
        false
    }
    fn allocates_zeros(&self) -> bool {
        // Not after a restart of this domain.
        false
    }
    fn page_size(&self) -> usize {
        4096
    }
}

struct Heap {
    used: UnsafeCell<usize>,
    heap: UnsafeCell<dlmalloc::Dlmalloc<Region>>,
}

// Safety: a protection domain is one thread.
unsafe impl Sync for Heap {}

#[global_allocator]
static HEAP: Heap = Heap {
    used: UnsafeCell::new(0),
    heap: UnsafeCell::new(dlmalloc::Dlmalloc::new_with_allocator(Region)),
};

// Safety: dlmalloc over a region this domain owns, on one thread.
unsafe impl GlobalAlloc for Heap {
    unsafe fn alloc(&self, shape: Shape) -> *mut u8 {
        unsafe { (*self.heap.get()).malloc(shape.size(), shape.align()) }
    }
    unsafe fn dealloc(&self, at: *mut u8, shape: Shape) {
        unsafe { (*self.heap.get()).free(at, shape.size(), shape.align()) }
    }
    unsafe fn realloc(&self, at: *mut u8, shape: Shape, size: usize) -> *mut u8 {
        unsafe { (*self.heap.get()).realloc(at, shape.size(), shape.align(), size) }
    }
}

// ---- the domain's state

enum Handle {
    Listener {
        listener: u64,
        port: u16,
    },
    Connection {
        socket: u64,
        port: u16,
        buffer: Vec<u8>,
        ended: bool,
    },
    /// A program that is not here, and what it says about that.
    Ended {
        error: String,
    },
}

#[derive(Default)]
struct State {
    store: Option<Store<Blocks>>,
    environment: BTreeMap<String, String>,
    handles: BTreeMap<i64, Handle>,
    next_handle: i64,
    /// Seconds since 1970 when this machine started.
    epoch_at_zero: u64,
    line: Vec<u8>,
    /// When the core on trial becomes the good one.
    trial_until: Option<u64>,
}

struct Shared(UnsafeCell<Option<State>>);
// Safety: a protection domain is one thread.
unsafe impl Sync for Shared {}
static STATE: Shared = Shared(UnsafeCell::new(None));

/// The state, for the length of one host word: no word calls another.
fn state() -> &'static mut State {
    // Safety: one thread, and no reference outlives the word that took it.
    unsafe { (*STATE.0.get()).get_or_insert_with(State::default) }
}

fn store(word: &str) -> Result<&'static mut Store<Blocks>, HostError> {
    state()
        .store
        .as_mut()
        .ok_or_else(|| error("host/io", format!("{word}: this machine has no disk")))
}

/// Tell the keeper this domain is alive.
fn pulse() {
    // Safety: this domain's page.
    unsafe {
        let page = PULSE as *mut u64;
        page.write_volatile(page.read_volatile().wrapping_add(1));
    }
}

fn ask(channel: Channel, operation: u64, words: [u64; 4]) -> [u64; 4] {
    // Safety: the channels are the ones the system description gives.
    unsafe { call(channel, operation, words) }
}

// ---- the disk

struct Blocks;

impl Blocks {
    fn request(operation: u64, sector: u64, count: usize) -> Result<(), StoreError> {
        pulse();
        match ask(channel::DISK, operation, [sector, count as u64, 0, 0])[0] {
            disk::OK => Ok(()),
            status => Err(StoreError::Device(status)),
        }
    }
}

impl Disk for Blocks {
    fn read(&mut self, sector: u64, into: &mut [u8]) -> Result<(), StoreError> {
        for (index, chunk) in into.chunks_mut(DISK_DATA_BYTES).enumerate() {
            let at = sector + (index * DISK_DATA_BYTES / SECTOR) as u64;
            Self::request(disk::READ, at, chunk.len() / SECTOR)?;
            // Safety: the shared pages, filled by the disk domain.
            unsafe {
                ptr::copy_nonoverlapping(DISK_DATA as *const u8, chunk.as_mut_ptr(), chunk.len());
            }
        }
        Ok(())
    }
    fn write(&mut self, sector: u64, from: &[u8]) -> Result<(), StoreError> {
        for (index, chunk) in from.chunks(DISK_DATA_BYTES).enumerate() {
            let at = sector + (index * DISK_DATA_BYTES / SECTOR) as u64;
            // Safety: as above.
            unsafe {
                ptr::copy_nonoverlapping(chunk.as_ptr(), DISK_DATA as *mut u8, chunk.len());
            }
            Self::request(disk::WRITE, at, chunk.len() / SECTOR)?;
        }
        Ok(())
    }
    fn flush(&mut self) -> Result<(), StoreError> {
        Self::request(disk::FLUSH, 0, 0)
    }
}

// ---- the console

struct Console;

impl Console {
    fn put(&mut self, bytes: &[u8]) {
        let mut filled = 0;
        let flush = |filled: &mut usize| {
            if *filled > 0 {
                let info = MessageInfo::new(*filled as u64, 0);
                // Safety: the console's channel; the count fits the page.
                unsafe { protected_call(channel::CONSOLE, info, [0; 4]) };
                *filled = 0;
            }
        };
        for byte in bytes {
            if filled + 2 > CONSOLE_OUT_BYTES {
                flush(&mut filled);
            }
            let line_end = *byte == b'\n';
            for byte in line_end.then_some(b'\r').into_iter().chain([*byte]) {
                // Safety: inside this domain's page.
                unsafe { ((CONSOLE_OUT + filled) as *mut u8).write_volatile(byte) };
                filled += 1;
            }
        }
        flush(&mut filled);
    }

    fn take() -> Option<u8> {
        let written = (CONSOLE_IN + console::WRITTEN) as *const u32;
        let read = (CONSOLE_IN + console::READ) as *mut u32;
        // Safety: the ring is mapped here; only this domain moves `read`.
        unsafe {
            let at = read.read_volatile();
            if at == written.read_volatile() {
                return None;
            }
            fence(Ordering::SeqCst);
            let byte = ((CONSOLE_IN + console::BYTES + at as usize % console::RING) as *const u8)
                .read_volatile();
            read.write_volatile(at.wrapping_add(1));
            Some(byte)
        }
    }
}

impl fmt::Write for Console {
    fn write_str(&mut self, text: &str) -> fmt::Result {
        self.put(text.as_bytes());
        Ok(())
    }
}

macro_rules! say {
    ($($part:tt)*) => {{ let _ = writeln!(Console, $($part)*); }};
}

// ---- io

fn io_print(args: &[Value]) -> Result<Value, HostError> {
    arity("io/print", args, 1)?;
    Console.put(as_text("io/print", &args[0])?.as_bytes());
    Ok(Value::Nil)
}

fn io_eprint(args: &[Value]) -> Result<Value, HostError> {
    arity("io/eprint", args, 1)?;
    Console.put(as_text("io/eprint", &args[0])?.as_bytes());
    Ok(Value::Nil)
}

/// A line typed at the terminal, echoed as it is typed.
fn io_read_line(args: &[Value]) -> Result<Value, HostError> {
    arity("io/read-line", args, 0)?;
    let line = &mut state().line;
    line.clear();
    loop {
        pulse();
        let Some(byte) = Console::take() else {
            let _ = sys::wait();
            continue;
        };
        match byte {
            b'\r' | b'\n' => {
                Console.put(b"\n");
                return Ok(text(take_text(line, true)));
            }
            8 | 127 => {
                while let Some(last) = line.pop() {
                    if last & 0xc0 != 0x80 {
                        Console.put(b"\x08 \x08");
                        break;
                    }
                }
            }
            b' '.. => {
                line.push(byte);
                Console.put(&[byte]);
            }
            _ => {}
        }
    }
}

// ---- files

fn store_error(word: &str, path: &str, problem: StoreError) -> HostError {
    error("host/io", format!("{word}: {path}: {problem}"))
}

fn path_of(word: &str, value: &Value) -> Result<String, HostError> {
    as_text(word, value).map(normalize)
}

fn fs_read(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/read", args, 1)?;
    let path = path_of("fs/read", &args[0])?;
    let store = store("fs/read")?;
    match store.tree().read(&path) {
        Some(bytes) => core::str::from_utf8(bytes)
            .map(text)
            .map_err(|_| error("host/encoding", format!("fs/read: {path} is not UTF-8"))),
        None if store.tree().is_directory(&path) => {
            Err(error("host/io", format!("fs/read: {path} is a directory")))
        }
        None => Ok(Value::Nil),
    }
}

fn fs_write(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/write", args, 2)?;
    let path = path_of("fs/write", &args[0])?;
    let contents = as_text("fs/write", &args[1])?.as_bytes();
    store("fs/write")?
        .write(&path, contents)
        .map_err(|problem| store_error("fs/write", &path, problem))?;
    Ok(Value::Nil)
}

fn fs_append_sync(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/append-sync", args, 2)?;
    let path = path_of("fs/append-sync", &args[0])?;
    let contents = as_text("fs/append-sync", &args[1])?.as_bytes();
    store("fs/append-sync")?
        .append(&path, contents)
        .map_err(|problem| store_error("fs/append-sync", &path, problem))?;
    Ok(Value::Nil)
}

fn fs_list(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/list", args, 1)?;
    let path = path_of("fs/list", &args[0])?;
    Ok(store("fs/list")?
        .tree()
        .list(&path)
        .map_or(Value::Nil, |names| {
            list(names.into_iter().map(text).collect())
        }))
}

fn fs_exists(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/exists?", args, 1)?;
    let path = path_of("fs/exists?", &args[0])?;
    let tree = store("fs/exists?")?.tree();
    Ok(Value::Bool(
        tree.read(&path).is_some() || tree.is_directory(&path),
    ))
}

fn fs_dir(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/dir?", args, 1)?;
    let path = path_of("fs/dir?", &args[0])?;
    Ok(Value::Bool(store("fs/dir?")?.tree().is_directory(&path)))
}

fn fs_mkdir(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/mkdir", args, 1)?;
    let path = path_of("fs/mkdir", &args[0])?;
    store("fs/mkdir")?
        .make_directory(&path)
        .map_err(|problem| store_error("fs/mkdir", &path, problem))?;
    Ok(Value::Nil)
}

fn fs_remove(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/remove", args, 1)?;
    let path = path_of("fs/remove", &args[0])?;
    store("fs/remove")?
        .remove(&path)
        .map(Value::Bool)
        .map_err(|problem| store_error("fs/remove", &path, problem))
}

fn fs_copy(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/copy", args, 2)?;
    let from = path_of("fs/copy", &args[0])?;
    let to = path_of("fs/copy", &args[1])?;
    let store = store("fs/copy")?;
    if let Some(data) = store.tree().read(&from).map(<[u8]>::to_vec) {
        return store
            .write(&to, &data)
            .map(|()| Value::Nil)
            .map_err(|problem| store_error("fs/copy", &to, problem));
    }
    if !store.tree().is_directory(&from) {
        return Err(error("host/io", format!("fs/copy: {from} does not exist")));
    }
    let files = under(store, &from);
    store
        .make_directory(&to)
        .map_err(|problem| store_error("fs/copy", &to, problem))?;
    for (name, data) in files {
        let path = format!("{to}{name}");
        store
            .write(&path, &data)
            .map_err(|problem| store_error("fs/copy", &path, problem))?;
    }
    Ok(Value::Nil)
}

fn fs_size(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/size", args, 1)?;
    let path = path_of("fs/size", &args[0])?;
    let tree = store("fs/size")?.tree();
    Ok(tree
        .read(&path)
        .map(<[u8]>::len)
        .or_else(|| tree.is_directory(&path).then_some(0))
        .map_or(Value::Nil, |size| Value::Int(size as i64)))
}

/// The files under a directory, by their path from it.
fn under(store: &Store<Blocks>, directory: &str) -> BTreeMap<String, Vec<u8>> {
    let prefix = format!("{directory}/");
    store
        .tree()
        .files()
        .filter(|(path, _)| path.starts_with(&prefix))
        .map(|(path, data)| (path[directory.len()..].to_string(), data.to_vec()))
        .collect()
}

// ---- processes: there are none
//
// A program is answered as a shell answers for one that is not installed:
// it ends at once with 127 and says why on its error stream. A caller that
// has a way without the program takes it.

const NOT_FOUND: i64 = 127;

fn not_found(word: &str, argv: &Value) -> Result<String, HostError> {
    let argv = as_list(word, argv)?;
    let Some(program) = argv.first() else {
        return Err(error("proc/argv", format!("{word} needs a program")));
    };
    Ok(format!(
        "{}: not found: Agel OS runs no processes\n",
        as_text(word, program)?
    ))
}

fn proc_run(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/run", args, 4)?;
    Ok(map(alloc::vec![
        ("code", Value::Int(NOT_FOUND)),
        ("out", text("")),
        ("err", text(not_found("proc/run", &args[0])?)),
        ("timed-out", Value::Bool(false)),
    ]))
}

fn proc_exec(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/exec", args, 2)?;
    Console.put(not_found("proc/exec", &args[0])?.as_bytes());
    Ok(Value::Int(NOT_FOUND))
}

fn proc_spawn(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/spawn", args, 3)?;
    let error = not_found("proc/spawn", &args[0])?;
    Ok(Value::Int(add(Handle::Ended { error })))
}

fn proc_open(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/open", args, 2)?;
    let error = not_found("proc/open", &args[0])?;
    Ok(Value::Int(add(Handle::Ended { error })))
}

fn ended(word: &str, value: &Value) -> Result<&'static mut String, HostError> {
    let id = as_int(word, value)?;
    match state().handles.get_mut(&id) {
        Some(Handle::Ended { error }) => Ok(error),
        _ => Err(missing(word, id)),
    }
}

fn proc_write(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/write", args, 2)?;
    ended("proc/write", &args[0])?;
    Ok(Value::Bool(false))
}

fn proc_read(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/read", args, 1)?;
    let error = core::mem::take(ended("proc/read", &args[0])?);
    Ok(map(alloc::vec![("out", text("")), ("err", text(error))]))
}

fn proc_status(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/status", args, 1)?;
    ended("proc/status", &args[0])?;
    Ok(Value::Int(NOT_FOUND))
}

fn proc_kill(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/kill", args, 1)?;
    ended("proc/kill", &args[0])?;
    Ok(Value::Nil)
}

fn proc_close(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/close", args, 1)?;
    let id = as_int("proc/close", &args[0])?;
    if matches!(state().handles.get(&id), Some(Handle::Ended { .. })) {
        state().handles.remove(&id);
    }
    Ok(Value::Nil)
}

// ---- clock and environment

fn clock_ms(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/ms", args, 0)?;
    Ok(Value::Int((sys::microseconds() / 1000) as i64))
}

fn clock_us(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/us", args, 0)?;
    Ok(Value::Int(sys::microseconds() as i64))
}

fn epoch_ms() -> u64 {
    state().epoch_at_zero * 1000 + sys::microseconds() / 1000
}

/// What time it is, from the keeper's calendar clock or the network.
fn seconds_now() -> Option<u64> {
    // Safety: the keeper's page, read-only here.
    let noted = unsafe { (NOTE as *const u64).add(note::EPOCH).read_volatile() };
    [noted, ask(channel::NET, net::STATUS, [0; 4])[2]]
        .into_iter()
        .find(|seconds| *seconds > EARLIEST && *seconds != net::NONE)
}

/// Settle the time once, before the core runs, so that it never jumps
/// under it: a core that sees years pass thinks it has been idle for them.
/// A machine without a calendar clock waits for the network to say; if it
/// does not, time goes on from the last start that knew.
fn set_clock() {
    let known = wait_for(Some(after_ms(CLOCK_WAIT_MS)), seconds_now);
    let Some(store) = state().store.as_mut() else {
        return;
    };
    let last = store
        .tree()
        .read(LAST_TIME)
        .and_then(|text| core::str::from_utf8(text).ok()?.parse().ok())
        .unwrap_or(EARLIEST);
    let now = known.unwrap_or(last);
    if known.is_none() {
        say!("os: nobody says what time it is; going on from the last start");
    }
    let _ = store.write(LAST_TIME, now.to_string().as_bytes());
    state().epoch_at_zero = now.saturating_sub(sys::microseconds() / 1_000_000);
}

fn clock_epoch_ms(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/epoch-ms", args, 0)?;
    Ok(Value::Int(epoch_ms() as i64))
}

/// Wait until `done` answers something or `deadline` passes.
fn wait_for<T>(deadline: Option<u64>, mut done: impl FnMut() -> Option<T>) -> Option<T> {
    loop {
        pulse();
        if let Some(value) = done() {
            return Some(value);
        }
        if deadline.is_some_and(|deadline| sys::microseconds() >= deadline) {
            return None;
        }
        let _ = sys::wait();
    }
}

fn after_ms(milliseconds: u64) -> u64 {
    sys::microseconds().saturating_add(milliseconds.saturating_mul(1000))
}

fn clock_sleep_ms(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/sleep-ms", args, 1)?;
    let time = u64::try_from(as_int("clock/sleep-ms", &args[0])?).unwrap_or(0);
    wait_for(Some(after_ms(time)), || None::<()>);
    Ok(Value::Nil)
}

fn env_get(args: &[Value]) -> Result<Value, HostError> {
    arity("env/get", args, 1)?;
    Ok(state()
        .environment
        .get(as_text("env/get", &args[0])?)
        .map_or(Value::Nil, |value| text(value.clone())))
}

fn env_cwd(args: &[Value]) -> Result<Value, HostError> {
    arity("env/cwd", args, 0)?;
    Ok(text("/"))
}

// ---- sockets

const WAIT_MS: u64 = 5000;

fn add(handle: Handle) -> i64 {
    let state = state();
    state.next_handle += 1;
    state.handles.insert(state.next_handle, handle);
    state.next_handle
}

fn missing(word: &str, id: i64) -> HostError {
    error(word, format!("{word}: no open handle {id}"))
}

fn connection(
    word: &str,
    value: &Value,
) -> Result<(u64, &'static mut Vec<u8>, &'static mut bool), HostError> {
    let id = as_int(word, value)?;
    match state().handles.get_mut(&id) {
        Some(Handle::Connection {
            socket,
            buffer,
            ended,
            ..
        }) => Ok((*socket, buffer, ended)),
        _ => Err(missing(word, id)),
    }
}

fn net_listen(args: &[Value]) -> Result<Value, HostError> {
    arity("net/listen", args, 1)?;
    let wanted = u16::try_from(as_int("net/listen", &args[0])?)
        .map_err(|_| error("net/listen", "net/listen: the port must be 0 to 65535"))?;
    let ports = if wanted == 0 {
        40_000..=40_100
    } else {
        wanted..=wanted
    };
    for port in ports {
        let listener = ask(channel::NET, net::LISTEN, [u64::from(port), 0, 0, 0])[0];
        if listener != net::NONE {
            return Ok(Value::Int(add(Handle::Listener { listener, port })));
        }
    }
    Ok(Value::Nil)
}

fn net_port(args: &[Value]) -> Result<Value, HostError> {
    arity("net/port", args, 1)?;
    let id = as_int("net/port", &args[0])?;
    match state().handles.get(&id) {
        Some(Handle::Listener { port, .. } | Handle::Connection { port, .. }) => {
            Ok(Value::Int(i64::from(*port)))
        }
        _ => Err(missing("net/port", id)),
    }
}

/// Whether a machine at `peer` may connect: `AGEL_OS_ALLOW` lists
/// addresses, `gateway` (the default: under an emulator, the computer it
/// runs on) or `any`. Whoever may connect may tell the agents what to do.
fn allowed(peer: u32) -> bool {
    let allow = state().environment.get("AGEL_OS_ALLOW");
    let gateway = ask(channel::NET, net::STATUS, [0; 4])[1];
    allow
        .map_or("gateway", String::as_str)
        .split([' ', ','])
        .any(|entry| match entry {
            "any" => true,
            "gateway" => u64::from(peer) == gateway,
            entry => address_of(entry) == Some(peer),
        })
}

fn net_accept(args: &[Value]) -> Result<Value, HostError> {
    arity("net/accept", args, 1)?;
    let id = as_int("net/accept", &args[0])?;
    let Some(Handle::Listener { listener, port }) = state().handles.get(&id) else {
        return Err(missing("net/accept", id));
    };
    let (listener, port) = (*listener, *port);
    loop {
        let [socket, peer, _, _] = ask(channel::NET, net::ACCEPT, [listener, 0, 0, 0]);
        if socket == net::NONE {
            return Ok(Value::Nil);
        }
        if allowed(peer as u32) {
            return Ok(Value::Int(add(Handle::Connection {
                socket,
                port,
                buffer: Vec::new(),
                ended: false,
            })));
        }
        ask(channel::NET, net::CLOSE, [socket, 0, 0, 0]);
    }
}

fn address_of(host: &str) -> Option<u32> {
    let mut parts = host.split('.');
    let mut address = 0;
    for _ in 0..4 {
        address = (address << 8) | u32::from(parts.next()?.parse::<u8>().ok()?);
    }
    parts.next().is_none().then_some(address)
}

fn resolve(host: &str) -> Option<u32> {
    if let Some(address) = address_of(host) {
        return Some(address);
    }
    if host == "gateway" {
        let gateway = ask(channel::NET, net::STATUS, [0; 4])[1];
        return (gateway != net::NONE && gateway != 0).then_some(gateway as u32);
    }
    wait_for(Some(after_ms(WAIT_MS)), || {
        let length = host.len().min(NET_BYTES);
        // Safety: this domain's page.
        unsafe { ptr::copy_nonoverlapping(host.as_ptr(), NET_OUT as *mut u8, length) };
        match ask(channel::NET, net::RESOLVE, [length as u64, 0, 0, 0]) {
            [net::RESOLVING, ..] => None,
            [net::RESOLVED, address, ..] => Some(Some(address as u32)),
            _ => Some(None),
        }
    })
    .flatten()
}

fn net_connect(args: &[Value]) -> Result<Value, HostError> {
    arity("net/connect", args, 2)?;
    let host = as_text("net/connect", &args[0])?;
    let port = u16::try_from(as_int("net/connect", &args[1])?)
        .map_err(|_| error("net/connect", "net/connect: the port must be 0 to 65535"))?;
    let Some(address) = resolve(host) else {
        return Ok(Value::Nil);
    };
    let words = [u64::from(address), u64::from(port), 0, 0];
    let socket = ask(channel::NET, net::CONNECT, words)[0];
    if socket == net::NONE {
        return Ok(Value::Nil);
    }
    let open = wait_for(Some(after_ms(WAIT_MS)), || {
        match ask(channel::NET, net::STATE, [socket, 0, 0, 0])[0] {
            net::CONNECTING => None,
            state => Some(state == net::OPEN),
        }
    });
    if open != Some(true) {
        ask(channel::NET, net::CLOSE, [socket, 0, 0, 0]);
        return Ok(Value::Nil);
    }
    Ok(Value::Int(add(Handle::Connection {
        socket,
        port,
        buffer: Vec::new(),
        ended: false,
    })))
}

/// Bring what a socket has received into its buffer.
fn pull(socket: u64, buffer: &mut Vec<u8>, ended: &mut bool) {
    while !*ended {
        let words = [socket, NET_BYTES as u64, 0, 0];
        let [length, over, _, _] = ask(channel::NET, net::RECEIVE, words);
        let length = (length as usize).min(NET_BYTES);
        // Safety: the shared pages, filled by the net domain.
        buffer
            .extend_from_slice(unsafe { core::slice::from_raw_parts(NET_IN as *const u8, length) });
        *ended = over != 0;
        if length == 0 {
            break;
        }
    }
}

fn net_recv(args: &[Value]) -> Result<Value, HostError> {
    arity("net/recv", args, 1)?;
    let (socket, buffer, ended) = connection("net/recv", &args[0])?;
    pull(socket, buffer, ended);
    if *ended && buffer.is_empty() {
        return Ok(Value::Nil);
    }
    Ok(text(take_text(buffer, *ended)))
}

fn net_send(args: &[Value]) -> Result<Value, HostError> {
    arity("net/send", args, 2)?;
    let (socket, _, _) = connection("net/send", &args[0])?;
    let mut rest = as_text("net/send", &args[1])?.as_bytes();
    // The time runs while nothing moves: a slow reader is not a gone one.
    while !rest.is_empty() {
        let length = rest.len().min(NET_BYTES);
        let taken = wait_for(Some(after_ms(WAIT_MS)), || {
            // Safety: this domain's page.
            unsafe { ptr::copy_nonoverlapping(rest.as_ptr(), NET_OUT as *mut u8, length) };
            match ask(channel::NET, net::SEND, [socket, length as u64, 0, 0])[0] {
                0 => None,
                taken => Some(taken),
            }
        });
        match taken {
            None | Some(net::NONE) => return Ok(Value::Bool(false)),
            Some(taken) => rest = &rest[(taken as usize).min(length)..],
        }
    }
    Ok(Value::Bool(true))
}

fn net_close(args: &[Value]) -> Result<Value, HostError> {
    arity("net/close", args, 1)?;
    let id = as_int("net/close", &args[0])?;
    match state().handles.remove(&id) {
        Some(Handle::Listener { listener, .. }) => {
            ask(channel::NET, net::UNLISTEN, [listener, 0, 0, 0]);
        }
        Some(Handle::Connection { socket, .. }) => {
            ask(channel::NET, net::CLOSE, [socket, 0, 0, 0]);
        }
        Some(Handle::Ended { .. }) | None => {}
    }
    Ok(Value::Nil)
}

fn io_wait(args: &[Value]) -> Result<Value, HostError> {
    arity("io/wait", args, 2)?;
    let wanted = as_list("io/wait", &args[0])?
        .iter()
        .map(|value| {
            let id = as_int("io/wait", value)?;
            if state().handles.contains_key(&id) {
                Ok(id)
            } else {
                Err(missing("io/wait", id))
            }
        })
        .collect::<Result<Vec<_>, _>>()?;
    let deadline = match &args[1] {
        Value::Nil => None,
        value => Some(after_ms(
            u64::try_from(as_int("io/wait", value)?).unwrap_or(0),
        )),
    };
    prove();
    let ready = wait_for(deadline, || {
        let [sockets, listeners, _, _] = ask(channel::NET, net::READY, [0; 4]);
        let ready: Vec<Value> = wanted
            .iter()
            .filter(|id| match state().handles.get_mut(id) {
                Some(Handle::Listener { listener, .. }) => listeners & (1 << *listener) != 0,
                Some(Handle::Connection {
                    socket,
                    buffer,
                    ended,
                    ..
                }) => {
                    if sockets & (1 << *socket) != 0 {
                        pull(*socket, buffer, ended);
                    }
                    *ended || complete_prefix(buffer) > 0
                }
                Some(Handle::Ended { .. }) => true,
                None => false,
            })
            .map(|id| Value::Int(*id))
            .collect();
        (!ready.is_empty()).then_some(ready)
    });
    Ok(list(ready.unwrap_or_default()))
}

// ---- evaluation

fn options(fuel: u64, depth: usize) -> EvaluationOptions {
    EvaluationOptions {
        budget: Budget {
            fuel,
            max_call_depth: depth,
            max_collection_len: usize::MAX >> 1,
            max_source_bytes: 64 << 20,
            max_parse_depth: 1024,
            ..Budget::default()
        },
        host: HOST,
        ..EvaluationOptions::default()
    }
}

fn agel_eval(args: &[Value]) -> Result<Value, HostError> {
    arity("agel/eval", args, 2)?;
    let source = as_text("agel/eval", &args[0])?;
    let fuel = u64::try_from(as_int("agel/eval", &args[1])?).unwrap_or(0);
    let mut world = World::new(0);
    world.install_host(HOST);
    Ok(match world.evaluate_with(source, &options(fuel, 512)) {
        Ok(commit) => map(alloc::vec![
            ("ok", Value::Bool(true)),
            ("values", list(commit.values)),
            ("steps", Value::Int(commit.steps_used as i64)),
        ]),
        Err(problem) => {
            let (kind, message) = match problem {
                TransactionError::Eval(problem) => (
                    problem.condition.kind.clone(),
                    problem.condition.message.clone(),
                ),
                other => ("read".to_string(), other.to_string()),
            };
            map(alloc::vec![
                ("ok", Value::Bool(false)),
                ("kind", text(kind)),
                ("message", text(message)),
            ])
        }
    })
}

const HOST: &[HostWord] = &[
    word("io/print", io_print),
    word("io/eprint", io_eprint),
    word("io/read-line", io_read_line),
    word("fs/read", fs_read),
    word("fs/write", fs_write),
    word("fs/append-sync", fs_append_sync),
    word("fs/list", fs_list),
    word("fs/exists?", fs_exists),
    word("fs/dir?", fs_dir),
    word("fs/mkdir", fs_mkdir),
    word("fs/remove", fs_remove),
    word("fs/copy", fs_copy),
    word("fs/size", fs_size),
    word("proc/run", proc_run),
    word("proc/exec", proc_exec),
    word("clock/ms", clock_ms),
    word("clock/us", clock_us),
    word("clock/epoch-ms", clock_epoch_ms),
    word("clock/sleep-ms", clock_sleep_ms),
    word("env/get", env_get),
    word("env/cwd", env_cwd),
    word("text/find", text_find),
    word("text/split", text_split),
    word("text/join", text_join),
    word("text/replace-all", text_replace_all),
    word("text/trim", text_trim),
    word("int->text", int_to_text),
    word("text->int", text_to_int),
    word("symbol->text", symbol_to_text),
    word("agel/read", agel_read),
    word("agel/print", agel_print),
    word("agel/eval", agel_eval),
    word("net/listen", net_listen),
    word("net/port", net_port),
    word("net/accept", net_accept),
    word("net/connect", net_connect),
    word("net/recv", net_recv),
    word("net/send", net_send),
    word("net/close", net_close),
    word("proc/spawn", proc_spawn),
    word("proc/open", proc_open),
    word("proc/write", proc_write),
    word("proc/read", proc_read),
    word("proc/status", proc_status),
    word("proc/kill", proc_kill),
    word("proc/close", proc_close),
    word("io/wait", io_wait),
];

/// Evaluate the core's files in a fresh world and apply `main`; its
/// integer answer, as a process's exit status.
fn run_core(arguments: &[String]) -> Result<i64, String> {
    let read = |path: &str| -> Result<String, String> {
        store("core")
            .map_err(|problem| problem.message)?
            .tree()
            .read(path)
            .and_then(|bytes| core::str::from_utf8(bytes).ok())
            .map(ToString::to_string)
            .ok_or_else(|| format!("{path} is missing"))
    };
    let mut world = World::new(0);
    world.install_host(HOST);
    let options = options(1 << 62, CALL_DEPTH);
    for file in read(&format!("{CORE}/manifest"))?.lines() {
        let file = file.trim();
        if file.is_empty() {
            continue;
        }
        pulse();
        let source = read(&format!("{CORE}/{file}"))?;
        world
            .evaluate_with(&source, &options)
            .map_err(|problem| format!("{file}: {problem}"))?;
    }
    let arguments = Value::list(arguments.iter().map(|a| text(a.clone())).collect());
    let commit = world
        .evaluate_with(&format!("(main (quote {arguments}))"), &options)
        .map_err(|problem| format!("main: {problem}"))?;
    Ok(match commit.values.last() {
        Some(Value::Int(status)) => *status,
        _ => 0,
    })
}

// ---- the core's versions

/// The last core that proved itself: the copy kept when it did, or, before
/// any swap, the seed.
fn good_core(store: &mut Store<Blocks>) -> Result<BTreeMap<String, Vec<u8>>, StoreError> {
    let good = under(store, GOOD);
    if good.contains_key("/manifest") {
        return Ok(good);
    }
    seed_core(store)
}

fn seed_core(store: &mut Store<Blocks>) -> Result<BTreeMap<String, Vec<u8>>, StoreError> {
    let prefix = format!("{CORE}/");
    Ok(store
        .seed()?
        .files()
        .filter(|(path, _)| path.starts_with(&prefix))
        .map(|(path, data)| (path[CORE.len()..].to_string(), data.to_vec()))
        .collect())
}

/// Make `directory` hold exactly `files`, writing only what differs. The
/// names that did.
fn replace(
    store: &mut Store<Blocks>,
    directory: &str,
    files: &BTreeMap<String, Vec<u8>>,
) -> Result<Vec<String>, StoreError> {
    let old = under(store, directory);
    let mut changed = Vec::new();
    for (name, data) in files {
        if old.get(name) != Some(data) {
            store.write(&format!("{directory}{name}"), data)?;
            changed.push(name[1..].to_string());
        }
    }
    for name in old.keys().filter(|name| !files.contains_key(*name)) {
        store.remove(&format!("{directory}{name}"))?;
        changed.push(name[1..].to_string());
    }
    Ok(changed)
}

/// Keep the core on trial once it has served long enough.
fn prove() {
    let state = state();
    let due = state
        .trial_until
        .is_some_and(|until| sys::microseconds() >= until);
    let (true, Some(store)) = (due, state.store.as_mut()) else {
        return;
    };
    state.trial_until = None;
    let core = under(store, CORE);
    let kept = replace(store, GOOD, &core).and_then(|_| store.remove(TRIAL));
    match kept {
        Ok(_) => say!("os: the new core has proved itself and is now the good one"),
        Err(problem) => say!("os: the new core could not be kept: {problem}"),
    }
}

/// A line in the changes log `(reflect "changes")` reads.
fn log_change(outcome: &str, what: &[String]) {
    let time = epoch_ms();
    let home = state()
        .environment
        .get("ULTIMATE_HOME")
        .cloned()
        .unwrap_or_else(|| "/home/ultimate".into());
    let path = format!("{home}/changes.agel");
    let Some(store) = state().store.as_mut() else {
        return;
    };
    let number = store
        .tree()
        .read(&path)
        .map_or(0, |data| data.iter().filter(|byte| **byte == b'\n').count());
    let what = text(what.join(", "));
    let line = format!("({time} core {} {outcome} {what})\n", number + 1);
    let _ = store.append(&path, line.as_bytes());
}

fn roll_back(to_seed: bool) -> Result<Vec<String>, StoreError> {
    let Some(store) = state().store.as_mut() else {
        return Err(StoreError::NoStore);
    };
    let core = if to_seed {
        seed_core(store)?
    } else {
        good_core(store)?
    };
    let changed = replace(store, CORE, &core)?;
    store.remove(TRIAL)?;
    state().trial_until = None;
    log_change("rolled-back", &changed);
    Ok(changed)
}

/// The core asked to be swapped for its current source. What the
/// conversation that asked is told.
fn swap() -> Result<String, StoreError> {
    say!("os: testing the changed core");
    match run_core(&["self-test".into()]) {
        Ok(0) => {}
        outcome => {
            let why = match outcome {
                Ok(status) => format!("its self-test ended with {status}"),
                Err(problem) => problem,
            };
            say!("os: the changed core failed: {why}; rolling back");
            let changed = roll_back(false)?;
            return Ok(format!(
                "Build rolled back: the new core failed ({why}), so the last good core was restored over {}.",
                changed.join(", ")
            ));
        }
    }
    let changed = {
        let Some(store) = state().store.as_mut() else {
            return Err(StoreError::NoStore);
        };
        let good = good_core(store)?;
        let new = under(store, CORE);
        store.write(TRIAL, b"0")?;
        new.iter()
            .filter(|(name, data)| good.get(*name) != Some(data))
            .map(|(name, _)| name[1..].to_string())
            .chain(
                good.keys()
                    .filter(|name| !new.contains_key(*name))
                    .map(|name| name[1..].to_string()),
            )
            .collect::<Vec<_>>()
    };
    log_change("swapped", &changed);
    say!("os: swapped to the changed core ({})", changed.join(", "));
    Ok("Build changed: the core restarted on its current source.".into())
}

// ---- starting

/// What happened to the last start of this domain, and what to do about it.
fn recover() -> Option<String> {
    // Safety: the keeper's page, read-only here.
    let (restarts, reason) = unsafe {
        let page = NOTE as *const u64;
        (
            page.add(note::RESTARTS).read_volatile(),
            page.add(note::REASON).read_volatile(),
        )
    };
    let store = state().store.as_mut()?;
    let trials = store
        .tree()
        .read(TRIAL)
        .map(|data| data.first().map_or(0, |byte| byte.wrapping_sub(b'0')));
    let why = match reason {
        note::PANIC => "it ran out of memory or panicked",
        note::SILENCE => "it stopped answering",
        _ => "it faulted",
    };
    let rolled = match (reason, trials) {
        // The power went during a trial: give it a few starts to prove
        // itself, since the power is not its doing.
        (note::FIRST_START, Some(count)) if count < 3 => {
            let _ = store.write(TRIAL, &[b'0' + count + 1]);
            return None;
        }
        (note::FIRST_START, None) => return None,
        (_, Some(_)) => roll_back(false),
        (_, None) if restarts.is_multiple_of(6) => roll_back(true),
        (_, None) if restarts.is_multiple_of(3) => roll_back(false),
        _ => return None,
    };
    match rolled {
        Ok(changed) => {
            say!("os: went back to an earlier core ({})", changed.join(", "));
            Some(format!(
                "Build rolled back: the new core stopped the system ({why}), so the last good core was restored over {}.",
                changed.join(", ")
            ))
        }
        Err(problem) => {
            say!("os: the earlier core could not be restored: {problem}");
            None
        }
    }
}

fn load_environment() {
    let state = state();
    let Some(store) = &state.store else { return };
    let source = store.tree().read("/os/env").unwrap_or_default();
    for line in String::from_utf8_lossy(source).lines() {
        if let Some((name, value)) = line.split_once('=') {
            if !name.starts_with('#') {
                state
                    .environment
                    .insert(name.trim().to_string(), value.trim().to_string());
            }
        }
    }
}

/// The core's arguments, one to a line in `/os/boot`.
fn boot_arguments() -> Vec<String> {
    state()
        .store
        .as_ref()
        .and_then(|store| store.tree().read("/os/boot"))
        .map(|source| {
            String::from_utf8_lossy(source)
                .lines()
                .map(str::trim)
                .filter(|line| !line.is_empty() && !line.starts_with('#'))
                .map(ToString::to_string)
                .collect()
        })
        .unwrap_or_else(|| alloc::vec!["serve".into()])
}

fn run() -> ! {
    say!("Agel OS on seL4");
    ask(channel::NET, net::RESET, [0; 4]);
    let started = sys::microseconds();
    match Store::open(Blocks) {
        Ok(store) => {
            let (used, room) = store.usage();
            say!(
                "os: {} files, {} of {} KiB, opened in {} ms",
                store.tree().files().count(),
                used / 1024,
                room / 1024,
                (sys::microseconds() - started) / 1000
            );
            state().store = Some(store);
        }
        Err(problem) => say!("os: no store: {problem}"),
    }
    load_environment();
    set_clock();
    let mut message = recover();
    let mut failures = 0_u32;
    loop {
        let on_trial = store("os").is_ok_and(|store| store.tree().read(TRIAL).is_some());
        state().trial_until = on_trial.then(|| sys::microseconds() + TRIAL_US);
        let mut arguments = boot_arguments();
        if let Some(note) = message.take() {
            arguments.push("--swap-note".into());
            arguments.push(note);
        }
        let outcome = run_core(&arguments);
        // What the core left open goes with it.
        ask(channel::NET, net::RESET, [0; 4]);
        state().handles.clear();
        match outcome {
            Ok(SWAP) => {
                failures = 0;
                match swap() {
                    Ok(note) => message = Some(note),
                    Err(problem) => say!("os: the swap failed: {problem}"),
                }
            }
            outcome => {
                match &outcome {
                    Ok(status) => say!("os: the core ended with {status}"),
                    Err(problem) => say!("os: the core failed: {problem}"),
                }
                let failed = outcome != Ok(0);
                failures = if failed { failures + 1 } else { 0 };
                if failed && (state().trial_until.is_some() || failures.is_multiple_of(3)) {
                    match roll_back(failures.is_multiple_of(6)) {
                        Ok(changed) => {
                            let files = changed.join(", ");
                            say!("os: went back to an earlier core ({files})");
                            message = Some(format!(
                                "Build rolled back: the new core failed while running, so the last good core was restored over {files}."
                            ));
                        }
                        Err(problem) => say!("os: could not go back: {problem}"),
                    }
                }
                let pause = 500 << failures.min(6);
                wait_for(Some(after_ms(pause)), || None::<()>);
            }
        }
    }
}

/// Where this domain starts, the first time and every time the keeper
/// starts it again. Its writable statics are set here, not trusted: after a
/// restart they hold whatever the last run left.
extern "C" fn start() -> ! {
    // Safety: one thread, before anything is allocated.
    unsafe {
        *HEAP.used.get() = 0;
        HEAP.heap
            .get()
            .write(dlmalloc::Dlmalloc::new_with_allocator(Region));
        STATE.0.get().write(None);
        let page = PULSE as *mut u64;
        page.add(1).write_volatile(start as *const () as u64);
    }
    run()
}

#[no_mangle]
pub extern "C" fn init() {
    let stack = WORLD_STACK + WORLD_STACK_BYTES;
    // Safety: moves to this domain's own stack region and never returns.
    unsafe {
        core::arch::asm!(
            "mov sp, {stack}",
            "mov x29, xzr",
            "mov x30, xzr",
            "br {start}",
            stack = in(reg) stack,
            start = in(reg) start as *const () as usize,
            options(noreturn),
        )
    }
}

#[no_mangle]
pub extern "C" fn notified(_channel: Channel) {}

/// Say why, then fault where the keeper knows it for a panic.
#[panic_handler]
fn panic(info: &core::panic::PanicInfo<'_>) -> ! {
    say!("world: {info}");
    // Safety: always faults; the keeper restarts this domain.
    unsafe {
        (PANIC_ADDRESS as *mut u64).write_volatile(0);
        loop {
            core::arch::asm!("wfe", options(nomem, nostack));
        }
    }
}
