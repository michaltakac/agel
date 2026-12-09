//! `agel-host`: runs Agel programs with the host contract.
//!
//! The contract is a table of host words — files, processes, clock, text
//! search, and reading, printing and evaluating Agel data — that both Agel
//! implementations provide under the same names (`seeds/nim` has the same
//! table). Programs written against it, such as `ultimate/`, run on either.
//! `docs/host-contract.md` lists every word.
//!
//! Usage: `agel-host [--fuel N] [--depth N] [--stats] FILE... [-- ARG...]`.
//! Each file is one transaction; then, when the files define `main`, the
//! runner applies it to the list of arguments, and an integer result is the
//! exit status.

mod events;

use agel_core::{
    Budget, EvaluationOptions, Expr, HostError, HostWord, ReadLimits, TransactionError, Value,
    World,
};
use std::collections::BTreeMap;
use std::fs;
use std::io::{self, BufRead, Read, Write};
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};
use std::sync::OnceLock;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const OUTPUT_LIMIT: usize = 4 * 1024 * 1024;
const STACK_BYTES: usize = 1 << 30;

fn started() -> Instant {
    static START: OnceLock<Instant> = OnceLock::new();
    *START.get_or_init(Instant::now)
}

fn error(kind: &str, message: impl Into<String>) -> HostError {
    HostError {
        kind: kind.into(),
        message: message.into(),
    }
}

fn text(value: impl Into<String>) -> Value {
    Value::text(value.into())
}

fn list(values: Vec<Value>) -> Value {
    if values.is_empty() {
        Value::Nil
    } else {
        Value::list(values)
    }
}

fn map(entries: Vec<(&str, Value)>) -> Value {
    Value::map(
        entries
            .into_iter()
            .map(|(key, value)| (Value::Symbol(key.into()), value))
            .collect(),
    )
}

fn arity(word: &str, args: &[Value], expected: usize) -> Result<(), HostError> {
    if args.len() == expected {
        Ok(())
    } else {
        Err(error(
            "arity",
            format!("{word} expects {expected} arguments, got {}", args.len()),
        ))
    }
}

fn as_text<'a>(word: &str, value: &'a Value) -> Result<&'a str, HostError> {
    match value {
        Value::String(text) => Ok(text),
        other => Err(error("type", format!("{word} expects text, got {other}"))),
    }
}

fn as_int(word: &str, value: &Value) -> Result<i64, HostError> {
    match value {
        Value::Int(n) => Ok(*n),
        other => Err(error(
            "type",
            format!("{word} expects an integer, got {other}"),
        )),
    }
}

fn as_list(word: &str, value: &Value) -> Result<Vec<Value>, HostError> {
    match value {
        Value::Nil => Ok(Vec::new()),
        Value::List(values) => Ok(values.to_vec()),
        other => Err(error("type", format!("{word} expects a list, got {other}"))),
    }
}

fn optional_text<'a>(word: &str, value: &'a Value) -> Result<Option<&'a str>, HostError> {
    match value {
        Value::Nil => Ok(None),
        other => as_text(word, other).map(Some),
    }
}

fn io_error(word: &str, problem: io::Error) -> HostError {
    error("host/io", format!("{word}: {problem}"))
}

// ---- io ----

fn io_print(args: &[Value]) -> Result<Value, HostError> {
    arity("io/print", args, 1)?;
    let mut out = io::stdout().lock();
    out.write_all(as_text("io/print", &args[0])?.as_bytes())
        .and_then(|()| out.flush())
        .map_err(|problem| io_error("io/print", problem))?;
    Ok(Value::Nil)
}

fn io_eprint(args: &[Value]) -> Result<Value, HostError> {
    arity("io/eprint", args, 1)?;
    let mut out = io::stderr().lock();
    out.write_all(as_text("io/eprint", &args[0])?.as_bytes())
        .and_then(|()| out.flush())
        .map_err(|problem| io_error("io/eprint", problem))?;
    Ok(Value::Nil)
}

fn io_read_line(args: &[Value]) -> Result<Value, HostError> {
    arity("io/read-line", args, 0)?;
    let mut line = String::new();
    let read = io::stdin()
        .lock()
        .read_line(&mut line)
        .map_err(|problem| io_error("io/read-line", problem))?;
    if read == 0 {
        return Ok(Value::Nil);
    }
    while line.ends_with('\n') || line.ends_with('\r') {
        line.pop();
    }
    Ok(text(line))
}

// ---- files ----

fn fs_read(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/read", args, 1)?;
    let path = as_text("fs/read", &args[0])?;
    match fs::read(path) {
        Ok(bytes) => String::from_utf8(bytes)
            .map(text)
            .map_err(|_| error("host/encoding", format!("fs/read: {path} is not UTF-8"))),
        Err(problem) if problem.kind() == io::ErrorKind::NotFound => Ok(Value::Nil),
        Err(problem) => Err(io_error("fs/read", problem)),
    }
}

fn ensure_parent(path: &Path) -> io::Result<()> {
    match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => fs::create_dir_all(parent),
        _ => Ok(()),
    }
}

fn fs_write(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/write", args, 2)?;
    let path = Path::new(as_text("fs/write", &args[0])?);
    let contents = as_text("fs/write", &args[1])?;
    let temporary = path.with_extension(format!(
        "{}agel-tmp",
        path.extension()
            .map(|extension| format!("{}.", extension.to_string_lossy()))
            .unwrap_or_default()
    ));
    ensure_parent(path)
        .and_then(|()| fs::write(&temporary, contents))
        .and_then(|()| fs::rename(&temporary, path))
        .map_err(|problem| io_error("fs/write", problem))?;
    Ok(Value::Nil)
}

fn fs_append_sync(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/append-sync", args, 2)?;
    let path = Path::new(as_text("fs/append-sync", &args[0])?);
    let contents = as_text("fs/append-sync", &args[1])?;
    ensure_parent(path)
        .and_then(|()| {
            let mut file = fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(path)?;
            file.write_all(contents.as_bytes())?;
            file.sync_data()
        })
        .map_err(|problem| io_error("fs/append-sync", problem))?;
    Ok(Value::Nil)
}

fn fs_list(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/list", args, 1)?;
    let path = as_text("fs/list", &args[0])?;
    let entries = match fs::read_dir(path) {
        Ok(entries) => entries,
        Err(problem) if problem.kind() == io::ErrorKind::NotFound => return Ok(Value::Nil),
        Err(problem) => return Err(io_error("fs/list", problem)),
    };
    let mut names = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|problem| io_error("fs/list", problem))?;
        let mut name = entry.file_name().to_string_lossy().into_owned();
        if entry.path().is_dir() {
            name.push('/');
        }
        names.push(name);
    }
    names.sort();
    Ok(list(names.into_iter().map(text).collect()))
}

fn fs_exists(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/exists?", args, 1)?;
    Ok(Value::Bool(
        Path::new(as_text("fs/exists?", &args[0])?).exists(),
    ))
}

fn fs_dir(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/dir?", args, 1)?;
    Ok(Value::Bool(
        Path::new(as_text("fs/dir?", &args[0])?).is_dir(),
    ))
}

fn fs_mkdir(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/mkdir", args, 1)?;
    fs::create_dir_all(as_text("fs/mkdir", &args[0])?)
        .map_err(|problem| io_error("fs/mkdir", problem))?;
    Ok(Value::Nil)
}

fn fs_remove(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/remove", args, 1)?;
    let path = Path::new(as_text("fs/remove", &args[0])?);
    let result = if path.is_dir() {
        fs::remove_dir_all(path)
    } else {
        fs::remove_file(path)
    };
    match result {
        Ok(()) => Ok(Value::Bool(true)),
        Err(problem) if problem.kind() == io::ErrorKind::NotFound => Ok(Value::Bool(false)),
        Err(problem) => Err(io_error("fs/remove", problem)),
    }
}

fn copy_tree(from: &Path, to: &Path) -> io::Result<()> {
    if from.is_dir() {
        fs::create_dir_all(to)?;
        for entry in fs::read_dir(from)? {
            let entry = entry?;
            copy_tree(&entry.path(), &to.join(entry.file_name()))?;
        }
        Ok(())
    } else {
        ensure_parent(to)?;
        fs::copy(from, to).map(|_| ())
    }
}

fn fs_copy(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/copy", args, 2)?;
    copy_tree(
        Path::new(as_text("fs/copy", &args[0])?),
        Path::new(as_text("fs/copy", &args[1])?),
    )
    .map_err(|problem| io_error("fs/copy", problem))?;
    Ok(Value::Nil)
}

fn fs_size(args: &[Value]) -> Result<Value, HostError> {
    arity("fs/size", args, 1)?;
    match fs::metadata(as_text("fs/size", &args[0])?) {
        Ok(metadata) => Ok(Value::Int(
            i64::try_from(metadata.len()).unwrap_or(i64::MAX),
        )),
        Err(problem) if problem.kind() == io::ErrorKind::NotFound => Ok(Value::Nil),
        Err(problem) => Err(io_error("fs/size", problem)),
    }
}

// ---- processes ----

fn read_capped(mut source: impl Read) -> io::Result<String> {
    let mut bytes = Vec::new();
    let mut chunk = [0u8; 8192];
    let mut truncated = false;
    loop {
        let read = source.read(&mut chunk)?;
        if read == 0 {
            break;
        }
        if bytes.len() < OUTPUT_LIMIT {
            let room = OUTPUT_LIMIT - bytes.len();
            bytes.extend_from_slice(&chunk[..read.min(room)]);
            truncated |= read > room;
        } else {
            truncated = true;
        }
    }
    let mut out = String::from_utf8_lossy(&bytes).into_owned();
    if truncated {
        out.push_str("\n[output truncated]\n");
    }
    Ok(out)
}

fn command_for(word: &str, argv: &Value, cwd: &Value) -> Result<Command, HostError> {
    let argv = as_list(word, argv)?;
    let Some((program, rest)) = argv.split_first() else {
        return Err(error("proc/argv", format!("{word} needs a program")));
    };
    let mut command = Command::new(as_text(word, program)?);
    for argument in rest {
        command.arg(as_text(word, argument)?);
    }
    if let Some(directory) = optional_text(word, cwd)? {
        command.current_dir(directory);
    }
    Ok(command)
}

#[cfg(unix)]
fn own_group(command: &mut Command) {
    use std::os::unix::process::CommandExt;
    command.process_group(0);
}

#[cfg(not(unix))]
fn own_group(_command: &mut Command) {}

fn kill_group(pid: u32) {
    let _ = Command::new("kill")
        .arg("-KILL")
        .arg(format!("-{pid}"))
        .stderr(Stdio::null())
        .status();
}

/// `(proc/run argv cwd stdin timeout-ms)`: runs to completion with captured
/// output; a timeout kills the whole process group.
fn proc_run(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/run", args, 4)?;
    let mut command = command_for("proc/run", &args[0], &args[1])?;
    let input = optional_text("proc/run", &args[2])?.map(str::to_owned);
    let timeout = match &args[3] {
        Value::Nil => None,
        other => Some(Duration::from_millis(
            u64::try_from(as_int("proc/run", other)?).unwrap_or(0),
        )),
    };
    command
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    own_group(&mut command);
    let mut child = command
        .spawn()
        .map_err(|problem| error("proc/spawn", format!("proc/run: {problem}")))?;
    let writer = child.stdin.take().map(|mut stdin| {
        let input = input.unwrap_or_default();
        thread::spawn(move || {
            let _ = stdin.write_all(input.as_bytes());
        })
    });
    let stdout = child.stdout.take().expect("piped stdout");
    let stderr = child.stderr.take().expect("piped stderr");
    let out_reader = thread::spawn(move || read_capped(stdout));
    let err_reader = thread::spawn(move || read_capped(stderr));
    let begun = Instant::now();
    let mut timed_out = false;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) => {}
            Err(problem) => return Err(io_error("proc/run", problem)),
        }
        if timeout.is_some_and(|limit| begun.elapsed() >= limit) {
            timed_out = true;
            kill_group(child.id());
            let _ = child.kill();
            break child.wait().ok();
        }
        thread::sleep(Duration::from_millis(1));
    };
    if timed_out {
        kill_group(child.id());
    }
    if let Some(writer) = writer {
        let _ = writer.join();
    }
    let out = out_reader
        .join()
        .unwrap_or_else(|_| Ok(String::new()))
        .unwrap_or_default();
    let err = err_reader
        .join()
        .unwrap_or_else(|_| Ok(String::new()))
        .unwrap_or_default();
    let code = status
        .and_then(|status| status.code())
        .map_or(Value::Nil, |code| Value::Int(i64::from(code)));
    Ok(map(vec![
        ("code", code),
        ("out", text(out)),
        ("err", text(err)),
        ("timed-out", Value::Bool(timed_out)),
    ]))
}

/// `(proc/exec argv cwd)`: runs with this process's standard streams and
/// answers the exit code (`nil` when a signal ended it).
fn proc_exec(args: &[Value]) -> Result<Value, HostError> {
    arity("proc/exec", args, 2)?;
    let status = command_for("proc/exec", &args[0], &args[1])?
        .status()
        .map_err(|problem| error("proc/spawn", format!("proc/exec: {problem}")))?;
    Ok(status
        .code()
        .map_or(Value::Nil, |code| Value::Int(i64::from(code))))
}

// ---- clock and environment ----

fn clock_ms(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/ms", args, 0)?;
    Ok(Value::Int(
        i64::try_from(started().elapsed().as_millis()).unwrap_or(i64::MAX),
    ))
}

fn clock_us(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/us", args, 0)?;
    Ok(Value::Int(
        i64::try_from(started().elapsed().as_micros()).unwrap_or(i64::MAX),
    ))
}

fn clock_epoch_ms(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/epoch-ms", args, 0)?;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    Ok(Value::Int(
        i64::try_from(now.as_millis()).unwrap_or(i64::MAX),
    ))
}

fn clock_sleep_ms(args: &[Value]) -> Result<Value, HostError> {
    arity("clock/sleep-ms", args, 1)?;
    let millis = u64::try_from(as_int("clock/sleep-ms", &args[0])?).unwrap_or(0);
    thread::sleep(Duration::from_millis(millis));
    Ok(Value::Nil)
}

fn env_get(args: &[Value]) -> Result<Value, HostError> {
    arity("env/get", args, 1)?;
    Ok(std::env::var(as_text("env/get", &args[0])?).map_or(Value::Nil, text))
}

fn env_cwd(args: &[Value]) -> Result<Value, HostError> {
    arity("env/cwd", args, 0)?;
    std::env::current_dir()
        .map(|path| text(path.to_string_lossy()))
        .map_err(|problem| io_error("env/cwd", problem))
}

// ---- text ----

fn text_find(args: &[Value]) -> Result<Value, HostError> {
    arity("text/find", args, 3)?;
    let haystack = as_text("text/find", &args[0])?;
    let needle = as_text("text/find", &args[1])?;
    let start = usize::try_from(as_int("text/find", &args[2])?)
        .map_err(|_| error("text/range", "text/find: negative start"))?;
    if start > haystack.len() {
        return Ok(Value::Nil);
    }
    Ok(memfind(&haystack.as_bytes()[start..], needle.as_bytes())
        .map_or(Value::Nil, |at| Value::Int((start + at) as i64)))
}

fn memfind(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() {
        return Some(0);
    }
    let first = needle[0];
    let last_start = haystack.len().checked_sub(needle.len())?;
    let mut at = 0;
    while at <= last_start {
        let offset = haystack[at..=last_start].iter().position(|&b| b == first)?;
        at += offset;
        if &haystack[at..at + needle.len()] == needle {
            return Some(at);
        }
        at += 1;
    }
    None
}

fn text_split(args: &[Value]) -> Result<Value, HostError> {
    arity("text/split", args, 2)?;
    let source = as_text("text/split", &args[0])?;
    let separator = as_text("text/split", &args[1])?;
    if separator.is_empty() {
        return Err(error("text/range", "text/split: empty separator"));
    }
    Ok(list(source.split(separator).map(text).collect()))
}

fn text_join(args: &[Value]) -> Result<Value, HostError> {
    arity("text/join", args, 2)?;
    let parts = as_list("text/join", &args[0])?;
    let separator = as_text("text/join", &args[1])?;
    let mut out = String::new();
    for (index, part) in parts.iter().enumerate() {
        if index > 0 {
            out.push_str(separator);
        }
        out.push_str(as_text("text/join", part)?);
    }
    Ok(text(out))
}

fn text_replace_all(args: &[Value]) -> Result<Value, HostError> {
    arity("text/replace-all", args, 3)?;
    let source = as_text("text/replace-all", &args[0])?;
    let old = as_text("text/replace-all", &args[1])?;
    if old.is_empty() {
        return Err(error("text/range", "text/replace-all: empty pattern"));
    }
    Ok(text(
        source.replace(old, as_text("text/replace-all", &args[2])?),
    ))
}

fn text_trim(args: &[Value]) -> Result<Value, HostError> {
    arity("text/trim", args, 1)?;
    Ok(text(as_text("text/trim", &args[0])?.trim()))
}

fn int_to_text(args: &[Value]) -> Result<Value, HostError> {
    arity("int->text", args, 1)?;
    Ok(text(as_int("int->text", &args[0])?.to_string()))
}

fn text_to_int(args: &[Value]) -> Result<Value, HostError> {
    arity("text->int", args, 1)?;
    Ok(as_text("text->int", &args[0])?
        .parse::<i64>()
        .map_or(Value::Nil, Value::Int))
}

fn symbol_to_text(args: &[Value]) -> Result<Value, HostError> {
    arity("symbol->text", args, 1)?;
    match &args[0] {
        Value::Symbol(name) => Ok(text(name.clone())),
        other => Err(error(
            "type",
            format!("symbol->text expects a symbol, got {other}"),
        )),
    }
}

// ---- Agel data ----

fn datum(expression: &Expr) -> Value {
    match expression {
        Expr::Nil => Value::Nil,
        Expr::Bool(value) => Value::Bool(*value),
        Expr::Int(value) => Value::Int(*value),
        Expr::String(value) => Value::text(value.clone()),
        Expr::Symbol(name) | Expr::ScopedSymbol { name, .. } => Value::Symbol(name.clone()),
        Expr::List(items) => list(items.iter().map(datum).collect()),
    }
}

fn agel_read(args: &[Value]) -> Result<Value, HostError> {
    arity("agel/read", args, 1)?;
    let forms = agel_core::read_all_with_limits(
        as_text("agel/read", &args[0])?,
        ReadLimits {
            max_source_bytes: 64 << 20,
            max_depth: 4096,
        },
    )
    .map_err(|problem| error("read", problem.to_string()))?;
    Ok(list(forms.iter().map(datum).collect()))
}

fn agel_print(args: &[Value]) -> Result<Value, HostError> {
    arity("agel/print", args, 1)?;
    Ok(text(args[0].to_string()))
}

/// `(agel/eval source fuel)`: evaluates in a fresh world that has this host
/// table, one transaction, and answers what happened as data.
fn agel_eval(args: &[Value]) -> Result<Value, HostError> {
    arity("agel/eval", args, 2)?;
    let source = as_text("agel/eval", &args[0])?;
    let fuel = u64::try_from(as_int("agel/eval", &args[1])?).unwrap_or(0);
    let mut world = World::new(0);
    world.install_host(HOST);
    let options = EvaluationOptions {
        budget: Budget {
            fuel,
            max_call_depth: 512,
            ..Budget::default()
        },
        host: HOST,
        ..EvaluationOptions::default()
    };
    Ok(match world.evaluate_with(source, &options) {
        Ok(commit) => map(vec![
            ("ok", Value::Bool(true)),
            ("values", list(commit.values)),
            ("steps", Value::Int(commit.steps_used as i64)),
        ]),
        Err(TransactionError::Eval(problem)) => map(vec![
            ("ok", Value::Bool(false)),
            ("kind", text(problem.condition.kind.clone())),
            ("message", text(problem.condition.message.clone())),
        ]),
        Err(other) => map(vec![
            ("ok", Value::Bool(false)),
            ("kind", text("read")),
            ("message", text(other.to_string())),
        ]),
    })
}

const fn word(name: &'static str, call: fn(&[Value]) -> Result<Value, HostError>) -> HostWord {
    HostWord {
        name,
        capability: "",
        call,
    }
}

/// The host contract, Rust side. `seeds/nim/agel.nim` binds the same names.
pub const HOST: &[HostWord] = &[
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
    word("net/listen", events::net_listen),
    word("net/port", events::net_port),
    word("net/accept", events::net_accept),
    word("net/connect", events::net_connect),
    word("net/recv", events::net_recv),
    word("net/send", events::net_send),
    word("net/close", events::net_close),
    word("proc/spawn", events::proc_spawn),
    word("proc/open", events::proc_open),
    word("proc/write", events::proc_write),
    word("proc/read", events::proc_read),
    word("proc/status", events::proc_status),
    word("proc/kill", events::proc_kill),
    word("proc/close", events::proc_close),
    word("io/wait", events::io_wait),
];

struct Config {
    fuel: u64,
    depth: usize,
    stats: bool,
    files: Vec<String>,
    arguments: Vec<String>,
}

fn parse_args() -> Result<Config, String> {
    let mut config = Config {
        fuel: 1 << 62,
        depth: 20_000,
        stats: false,
        files: Vec::new(),
        arguments: Vec::new(),
    };
    let mut args = std::env::args().skip(1);
    while let Some(argument) = args.next() {
        match argument.as_str() {
            "--fuel" => {
                config.fuel = args
                    .next()
                    .and_then(|value| value.parse().ok())
                    .ok_or("--fuel needs a number")?;
            }
            "--depth" => {
                config.depth = args
                    .next()
                    .and_then(|value| value.parse().ok())
                    .ok_or("--depth needs a number")?;
            }
            "--stats" => config.stats = true,
            "--" => {
                config.arguments.extend(args.by_ref());
            }
            "-h" | "--help" => {
                return Err(
                    "usage: agel-host [--fuel N] [--depth N] [--stats] FILE... [-- ARG...]".into(),
                )
            }
            _ => config.files.push(argument),
        }
    }
    if config.files.is_empty() {
        return Err("usage: agel-host [--fuel N] [--depth N] [--stats] FILE... [-- ARG...]".into());
    }
    Ok(config)
}

fn run(config: Config) -> Result<i32, String> {
    started();
    let mut world = World::new(0);
    world.install_host(HOST);
    let options = EvaluationOptions {
        budget: Budget {
            fuel: config.fuel,
            max_call_depth: config.depth,
            max_collection_len: usize::MAX >> 1,
            max_source_bytes: 64 << 20,
            max_parse_depth: 4096,
            ..Budget::default()
        },
        host: HOST,
        ..EvaluationOptions::default()
    };
    let mut steps = 0u64;
    for file in &config.files {
        let source = fs::read_to_string(file).map_err(|problem| format!("{file}: {problem}"))?;
        let commit = world
            .evaluate_with(&source, &options)
            .map_err(|problem| format!("{file}: {problem}"))?;
        steps += commit.steps_used;
    }
    let mut status = 0;
    if world.binding("main").is_some() {
        let arguments = Value::List(config.arguments.iter().map(|a| text(a.clone())).collect());
        let call = if config.arguments.is_empty() {
            "(main nil)".to_owned()
        } else {
            format!("(main (quote {arguments}))")
        };
        let commit = world
            .evaluate_with(&call, &options)
            .map_err(|problem| format!("main: {problem}"))?;
        steps += commit.steps_used;
        if let Some(Value::Int(code)) = commit.values.last() {
            status = i32::try_from(*code).unwrap_or(1);
        }
    }
    if config.stats {
        let mut stats = BTreeMap::new();
        stats.insert("steps", steps.to_string());
        stats.insert("ms", started().elapsed().as_millis().to_string());
        eprintln!(
            "agel-host: {}",
            stats
                .iter()
                .map(|(key, value)| format!("{key}={value}"))
                .collect::<Vec<_>>()
                .join(" ")
        );
    }
    Ok(status)
}

fn main() -> ExitCode {
    let config = match parse_args() {
        Ok(config) => config,
        Err(message) => {
            eprintln!("{message}");
            return ExitCode::from(2);
        }
    };
    let worker = thread::Builder::new()
        .stack_size(STACK_BYTES)
        .spawn(move || run(config))
        .expect("spawn the evaluation thread");
    match worker.join() {
        Ok(Ok(status)) => ExitCode::from(u8::try_from(status & 0xff).unwrap_or(1)),
        Ok(Err(message)) => {
            eprintln!("agel-host: {message}");
            ExitCode::from(1)
        }
        Err(_) => {
            eprintln!("agel-host: the evaluator panicked");
            ExitCode::from(101)
        }
    }
}
