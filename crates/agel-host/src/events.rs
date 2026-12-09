//! The event words: sockets, background processes and `io/wait`
//! (`docs/host-contract.md`, "Event words").
//!
//! Every handle lives in one table behind a mutex. Background threads do
//! the blocking work — accepting, reading a socket, reading a process's
//! output, waiting for it to exit — and append to the table, then wake
//! `io/wait` through a condition variable. The evaluator thread only ever
//! takes what is already there, so no word but `io/wait`, `net/send` and
//! `net/connect` blocks.

use super::{
    arity, as_int, as_list, as_text, command_for, error, kill_group, list, map, own_group,
};
use super::{optional_text, text};
use agel_core::{HostError, Value};
use std::collections::{BTreeMap, VecDeque};
use std::io::{ErrorKind, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const SEND_TIMEOUT: Duration = Duration::from_secs(5);

struct Listener {
    port: u16,
    pending: VecDeque<TcpStream>,
    closed: Arc<AtomicBool>,
    acceptor: Option<JoinHandle<()>>,
}

struct Conn {
    stream: TcpStream,
    buffer: Vec<u8>,
    ended: bool,
}

struct Proc {
    pid: u32,
    out: Vec<u8>,
    err: Vec<u8>,
    out_ended: bool,
    err_ended: bool,
    exit: Option<i64>,
    /// For `proc/open`: the writer thread's queue; dropping it closes stdin.
    input: Option<Sender<String>>,
}

impl Proc {
    fn finished(&self) -> bool {
        self.exit.is_some() && self.out_ended && self.err_ended
    }
}

enum Handle {
    Listener(Listener),
    Conn(Conn),
    Proc(Proc),
}

impl Handle {
    fn ready(&self) -> bool {
        match self {
            Handle::Listener(listener) => !listener.pending.is_empty(),
            Handle::Conn(conn) => complete_prefix(&conn.buffer) > 0 || conn.ended,
            Handle::Proc(proc) => {
                complete_prefix(&proc.out) > 0 || complete_prefix(&proc.err) > 0 || proc.finished()
            }
        }
    }
}

#[derive(Default)]
struct Table {
    next: i64,
    handles: BTreeMap<i64, Handle>,
}

impl Table {
    fn add(&mut self, handle: Handle) -> i64 {
        self.next += 1;
        self.handles.insert(self.next, handle);
        self.next
    }
}

struct Hub {
    table: Mutex<Table>,
    wake: Condvar,
}

fn hub() -> &'static Hub {
    static HUB: OnceLock<Hub> = OnceLock::new();
    HUB.get_or_init(|| Hub {
        table: Mutex::new(Table::default()),
        wake: Condvar::new(),
    })
}

fn lock() -> MutexGuard<'static, Table> {
    hub()
        .table
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Runs `change` on a handle that may already be closed, then wakes waiters.
fn update(id: i64, change: impl FnOnce(&mut Handle)) {
    let mut table = lock();
    if let Some(handle) = table.handles.get_mut(&id) {
        change(handle);
    }
    drop(table);
    hub().wake.notify_all();
}

/// The text of `buffer` up to its last complete UTF-8 character (all of it
/// once the stream has ended), removed from the buffer. Invalid sequences
/// become U+FFFD.
fn take_text(buffer: &mut Vec<u8>, ended: bool) -> String {
    let cut = if ended {
        buffer.len()
    } else {
        complete_prefix(buffer)
    };
    let rest = buffer.split_off(cut);
    let taken = std::mem::replace(buffer, rest);
    String::from_utf8_lossy(&taken).into_owned()
}

fn complete_prefix(bytes: &[u8]) -> usize {
    let len = bytes.len();
    // A character is at most four bytes, so only the last three can start
    // an unfinished one.
    for back in 1..=len.min(3) {
        let byte = bytes[len - back];
        if byte & 0xC0 == 0x80 {
            continue;
        }
        let needed = match byte {
            0xC0..=0xDF => 2,
            0xE0..=0xEF => 3,
            0xF0..=0xF7 => 4,
            _ => 1,
        };
        return if back < needed { len - back } else { len };
    }
    len
}

fn handle_id(word: &str, value: &Value) -> Result<i64, HostError> {
    as_int(word, value)
}

fn missing(word: &str, id: i64) -> HostError {
    error(word, format!("{word}: no open handle {id}"))
}

// ---- sockets ----

/// `(net/listen port)`: a listener on 127.0.0.1, or nil when the port is taken.
pub fn net_listen(args: &[Value]) -> Result<Value, HostError> {
    arity("net/listen", args, 1)?;
    let port = u16::try_from(as_int("net/listen", &args[0])?)
        .map_err(|_| error("net/listen", "net/listen: the port must be 0 to 65535"))?;
    let listener = match TcpListener::bind(("127.0.0.1", port)) {
        Ok(listener) => listener,
        Err(problem) if problem.kind() == ErrorKind::AddrInUse => return Ok(Value::Nil),
        Err(problem) => return Err(error("net/listen", format!("net/listen: {problem}"))),
    };
    let bound = listener
        .local_addr()
        .map_err(|problem| error("net/listen", format!("net/listen: {problem}")))?
        .port();
    let closed = Arc::new(AtomicBool::new(false));
    let id = lock().add(Handle::Listener(Listener {
        port: bound,
        pending: VecDeque::new(),
        closed: Arc::clone(&closed),
        acceptor: None,
    }));
    let acceptor = thread::spawn(move || {
        for stream in listener.incoming() {
            if closed.load(Ordering::SeqCst) {
                return;
            }
            if let Ok(stream) = stream {
                let _ = stream.set_nodelay(true);
                update(id, |handle| {
                    if let Handle::Listener(listener) = handle {
                        listener.pending.push_back(stream);
                    }
                });
            }
        }
    });
    if let Some(Handle::Listener(listener)) = lock().handles.get_mut(&id) {
        listener.acceptor = Some(acceptor);
    }
    Ok(Value::Int(id))
}

/// `(net/port listener)`: the bound port.
pub fn net_port(args: &[Value]) -> Result<Value, HostError> {
    arity("net/port", args, 1)?;
    let id = handle_id("net/port", &args[0])?;
    match lock().handles.get(&id) {
        Some(Handle::Listener(listener)) => Ok(Value::Int(i64::from(listener.port))),
        Some(Handle::Conn(conn)) => conn
            .stream
            .local_addr()
            .map(|address| Value::Int(i64::from(address.port())))
            .map_err(|problem| error("net/port", format!("net/port: {problem}"))),
        _ => Err(missing("net/port", id)),
    }
}

fn open_conn(stream: TcpStream) -> Result<i64, HostError> {
    let reader = stream
        .try_clone()
        .map_err(|problem| error("net/accept", format!("net/accept: {problem}")))?;
    let id = lock().add(Handle::Conn(Conn {
        stream,
        buffer: Vec::new(),
        ended: false,
    }));
    thread::spawn(move || read_conn(id, reader));
    Ok(id)
}

fn read_conn(id: i64, mut reader: TcpStream) {
    let mut chunk = vec![0; 64 * 1024];
    loop {
        match reader.read(&mut chunk) {
            Ok(0) | Err(_) => {
                update(id, |handle| {
                    if let Handle::Conn(conn) = handle {
                        conn.ended = true;
                    }
                });
                return;
            }
            Ok(read) => update(id, |handle| {
                if let Handle::Conn(conn) = handle {
                    conn.buffer.extend_from_slice(&chunk[..read]);
                }
            }),
        }
    }
}

/// `(net/accept listener)`: a waiting connection, or nil.
pub fn net_accept(args: &[Value]) -> Result<Value, HostError> {
    arity("net/accept", args, 1)?;
    let id = handle_id("net/accept", &args[0])?;
    let stream = match lock().handles.get_mut(&id) {
        Some(Handle::Listener(listener)) => listener.pending.pop_front(),
        _ => return Err(missing("net/accept", id)),
    };
    match stream {
        Some(stream) => open_conn(stream).map(Value::Int),
        None => Ok(Value::Nil),
    }
}

/// `(net/connect host port)`: a connection, or nil when refused.
pub fn net_connect(args: &[Value]) -> Result<Value, HostError> {
    arity("net/connect", args, 2)?;
    let host = as_text("net/connect", &args[0])?;
    let port = u16::try_from(as_int("net/connect", &args[1])?)
        .map_err(|_| error("net/connect", "net/connect: the port must be 0 to 65535"))?;
    // A name that does not resolve is as unreachable as a refused port.
    let addresses: Vec<SocketAddr> = (host, port)
        .to_socket_addrs()
        .map(Iterator::collect)
        .unwrap_or_default();
    for address in addresses {
        if let Ok(stream) = TcpStream::connect_timeout(&address, SEND_TIMEOUT) {
            let _ = stream.set_nodelay(true);
            return open_conn(stream).map(Value::Int);
        }
    }
    Ok(Value::Nil)
}

/// `(net/recv conn)`: text since the last call; nil once closed and drained.
pub fn net_recv(args: &[Value]) -> Result<Value, HostError> {
    arity("net/recv", args, 1)?;
    let id = handle_id("net/recv", &args[0])?;
    match lock().handles.get_mut(&id) {
        Some(Handle::Conn(conn)) => {
            if conn.ended && conn.buffer.is_empty() {
                Ok(Value::Nil)
            } else {
                let ended = conn.ended;
                Ok(text(take_text(&mut conn.buffer, ended)))
            }
        }
        _ => Err(missing("net/recv", id)),
    }
}

/// `(net/send conn text)`: `#t` once written, `#f` if the peer is gone.
pub fn net_send(args: &[Value]) -> Result<Value, HostError> {
    arity("net/send", args, 2)?;
    let id = handle_id("net/send", &args[0])?;
    let payload = as_text("net/send", &args[1])?;
    // Write on a clone, outside the lock, so a slow peer blocks only this word.
    let stream = match lock().handles.get(&id) {
        Some(Handle::Conn(conn)) => conn.stream.try_clone(),
        _ => return Err(missing("net/send", id)),
    };
    let Ok(mut stream) = stream else {
        return Ok(Value::Bool(false));
    };
    let _ = stream.set_write_timeout(Some(SEND_TIMEOUT));
    Ok(Value::Bool(
        stream
            .write_all(payload.as_bytes())
            .and_then(|()| stream.flush())
            .is_ok(),
    ))
}

/// `(net/close handle)`: closes a listener or a connection.
pub fn net_close(args: &[Value]) -> Result<Value, HostError> {
    arity("net/close", args, 1)?;
    let id = handle_id("net/close", &args[0])?;
    let removed = lock().handles.remove(&id);
    match removed {
        Some(Handle::Conn(conn)) => {
            let _ = conn.stream.shutdown(Shutdown::Both);
        }
        Some(Handle::Listener(mut listener)) => {
            listener.closed.store(true, Ordering::SeqCst);
            // Wake the blocked accept so the thread drops the socket, and
            // wait for it: the port is free when this word answers.
            let _ = TcpStream::connect_timeout(
                &SocketAddr::from(([127, 0, 0, 1], listener.port)),
                SEND_TIMEOUT,
            );
            if let Some(acceptor) = listener.acceptor.take() {
                let _ = acceptor.join();
            }
        }
        Some(other) => {
            lock().handles.insert(id, other);
            return Err(error("net/close", format!("net/close: {id} is a process")));
        }
        None => {}
    }
    Ok(Value::Nil)
}

// ---- processes ----

/// `(proc/spawn argv cwd stdin)`: starts a process in its own group.
pub fn proc_spawn(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/spawn", args, 3)?;
    let input = optional_text("proc/spawn", &args[2])?.map(str::to_owned);
    start_proc("proc/spawn", &args[0], &args[1], input.map(Stdin::Once))
}

/// `(proc/open argv cwd)`: as `proc/spawn`, with stdin left open for
/// `proc/write`.
pub fn proc_open(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/open", args, 2)?;
    start_proc("proc/open", &args[0], &args[1], Some(Stdin::Open))
}

/// `(proc/write proc text)`: queues text for an opened process's stdin, in
/// order, without blocking; `#f` once stdin is closed or the process is gone.
/// `(proc/write proc nil)` closes stdin.
pub fn proc_write(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/write", args, 2)?;
    let id = handle_id("proc/write", &args[0])?;
    let payload = optional_text("proc/write", &args[1])?.map(str::to_owned);
    match lock().handles.get_mut(&id) {
        Some(Handle::Proc(proc)) => Ok(Value::Bool(match payload {
            None => proc.input.take().is_some(),
            Some(text) => proc
                .input
                .as_ref()
                .is_some_and(|queue| queue.send(text).is_ok()),
        })),
        _ => Err(missing("proc/write", id)),
    }
}

enum Stdin {
    Once(String),
    Open,
}

fn start_proc(
    word: &str,
    argv: &Value,
    cwd: &Value,
    stdin: Option<Stdin>,
) -> Result<Value, HostError> {
    let mut command = command_for(word, argv, cwd)?;
    command
        .stdin(if stdin.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    own_group(&mut command);
    let mut child = command
        .spawn()
        .map_err(|problem| error(word, format!("{word}: {problem}")))?;
    let mut queue = None;
    match (child.stdin.take(), stdin) {
        (Some(mut pipe), Some(Stdin::Once(input))) => {
            thread::spawn(move || {
                let _ = pipe.write_all(input.as_bytes());
            });
        }
        (Some(mut pipe), Some(Stdin::Open)) => {
            let (sender, receiver) = mpsc::channel::<String>();
            queue = Some(sender);
            thread::spawn(move || {
                for text in receiver {
                    if pipe
                        .write_all(text.as_bytes())
                        .and_then(|()| pipe.flush())
                        .is_err()
                    {
                        return;
                    }
                }
            });
        }
        _ => {}
    }
    let stdout = child.stdout.take().expect("piped stdout");
    let stderr = child.stderr.take().expect("piped stderr");
    let id = lock().add(Handle::Proc(Proc {
        pid: child.id(),
        out: Vec::new(),
        err: Vec::new(),
        out_ended: false,
        err_ended: false,
        exit: None,
        input: queue,
    }));
    thread::spawn(move || read_proc(id, stdout, false));
    thread::spawn(move || read_proc(id, stderr, true));
    thread::spawn(move || {
        let code = child
            .wait()
            .ok()
            .and_then(|status| status.code())
            .map_or(-1, i64::from);
        update(id, |handle| {
            if let Handle::Proc(proc) = handle {
                proc.exit = Some(code);
            }
        });
    });
    Ok(Value::Int(id))
}

fn read_proc(id: i64, mut source: impl Read, error_stream: bool) {
    let mut chunk = vec![0; 64 * 1024];
    loop {
        let read = source.read(&mut chunk).unwrap_or(0);
        update(id, |handle| {
            if let Handle::Proc(proc) = handle {
                match (read, error_stream) {
                    (0, false) => proc.out_ended = true,
                    (0, true) => proc.err_ended = true,
                    (_, false) => proc.out.extend_from_slice(&chunk[..read]),
                    (_, true) => proc.err.extend_from_slice(&chunk[..read]),
                }
            }
        });
        if read == 0 {
            return;
        }
    }
}

/// `(proc/read proc)`: `{out err}` since the last call.
pub fn proc_read(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/read", args, 1)?;
    let id = handle_id("proc/read", &args[0])?;
    match lock().handles.get_mut(&id) {
        Some(Handle::Proc(proc)) => {
            let (out_ended, err_ended) = (proc.out_ended, proc.err_ended);
            Ok(map(vec![
                ("out", text(take_text(&mut proc.out, out_ended))),
                ("err", text(take_text(&mut proc.err, err_ended))),
            ]))
        }
        _ => Err(missing("proc/read", id)),
    }
}

/// `(proc/status proc)`: nil until it exited and its output ended.
pub fn proc_status(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/status", args, 1)?;
    let id = handle_id("proc/status", &args[0])?;
    match lock().handles.get(&id) {
        Some(Handle::Proc(proc)) if proc.finished() => Ok(Value::Int(proc.exit.unwrap_or(-1))),
        Some(Handle::Proc(_)) => Ok(Value::Nil),
        _ => Err(missing("proc/status", id)),
    }
}

/// `(proc/kill proc)`: kills its process group.
pub fn proc_kill(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/kill", args, 1)?;
    let id = handle_id("proc/kill", &args[0])?;
    let target = match lock().handles.get(&id) {
        Some(Handle::Proc(proc)) => (proc.exit.is_none()).then_some(proc.pid),
        _ => return Err(missing("proc/kill", id)),
    };
    if let Some(pid) = target {
        kill_group(pid);
    }
    Ok(Value::Nil)
}

/// `(proc/close proc)`: kills it if running and frees the handle.
pub fn proc_close(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/close", args, 1)?;
    let id = handle_id("proc/close", &args[0])?;
    let removed = lock().handles.remove(&id);
    match removed {
        Some(Handle::Proc(proc)) => {
            if proc.exit.is_none() {
                kill_group(proc.pid);
            }
            Ok(Value::Nil)
        }
        Some(other) => {
            lock().handles.insert(id, other);
            Err(error(
                "proc/close",
                format!("proc/close: {id} is not a process"),
            ))
        }
        None => Ok(Value::Nil),
    }
}

// ---- waiting ----

/// `(io/wait handles timeout-ms)`: the listed handles that are ready.
pub fn io_wait(args: &[Value]) -> Result<Value, HostError> {
    arity("io/wait", args, 2)?;
    let ids = as_list("io/wait", &args[0])?
        .iter()
        .map(|value| handle_id("io/wait", value))
        .collect::<Result<Vec<_>, _>>()?;
    let deadline = match &args[1] {
        Value::Nil => None,
        other => Some(
            Instant::now()
                + Duration::from_millis(u64::try_from(as_int("io/wait", other)?).unwrap_or(0)),
        ),
    };
    let mut table = lock();
    loop {
        let ready: Vec<Value> = ids
            .iter()
            .filter(|id| table.handles.get(id).is_some_and(Handle::ready))
            .map(|id| Value::Int(*id))
            .collect();
        if !ready.is_empty() {
            return Ok(list(ready));
        }
        let wait = match deadline {
            None => Duration::from_secs(3600),
            Some(deadline) => {
                let now = Instant::now();
                if now >= deadline {
                    return Ok(Value::Nil);
                }
                deadline - now
            }
        };
        table = hub()
            .wake
            .wait_timeout(table, wait)
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .0;
    }
}
