//! The host words that need no operating system: text search, conversions,
//! and reading and printing Agel data, with the argument checks every host
//! word uses. `agel-host` and the seL4 world of Agel OS (`boot/os`) both
//! build their tables on these, so they answer alike.
#![no_std]

extern crate alloc;

use agel_core::{Expr, HostError, HostWord, ReadLimits, Value};
use alloc::format;
use alloc::string::{String, ToString};
use alloc::vec::Vec;

pub fn error(kind: &str, message: impl Into<String>) -> HostError {
    HostError {
        kind: kind.into(),
        message: message.into(),
    }
}

pub fn text(value: impl Into<String>) -> Value {
    Value::text(value.into())
}

pub fn list(values: Vec<Value>) -> Value {
    if values.is_empty() {
        Value::Nil
    } else {
        Value::list(values)
    }
}

pub fn map(entries: Vec<(&str, Value)>) -> Value {
    Value::map(
        entries
            .into_iter()
            .map(|(key, value)| (Value::Symbol(key.into()), value))
            .collect(),
    )
}

pub fn arity(word: &str, args: &[Value], expected: usize) -> Result<(), HostError> {
    if args.len() == expected {
        Ok(())
    } else {
        Err(error(
            "arity",
            format!("{word} expects {expected} arguments, got {}", args.len()),
        ))
    }
}

pub fn as_text<'a>(word: &str, value: &'a Value) -> Result<&'a str, HostError> {
    match value {
        Value::String(text) => Ok(text),
        other => Err(error("type", format!("{word} expects text, got {other}"))),
    }
}

pub fn as_int(word: &str, value: &Value) -> Result<i64, HostError> {
    match value {
        Value::Int(n) => Ok(*n),
        other => Err(error(
            "type",
            format!("{word} expects an integer, got {other}"),
        )),
    }
}

pub fn as_list(word: &str, value: &Value) -> Result<Vec<Value>, HostError> {
    match value {
        Value::Nil => Ok(Vec::new()),
        Value::List(values) => Ok(values.to_vec()),
        other => Err(error("type", format!("{word} expects a list, got {other}"))),
    }
}

pub fn optional_text<'a>(word: &str, value: &'a Value) -> Result<Option<&'a str>, HostError> {
    match value {
        Value::Nil => Ok(None),
        other => as_text(word, other).map(Some),
    }
}

// ---- text ----

pub fn text_find(args: &[Value]) -> Result<Value, HostError> {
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

pub fn text_split(args: &[Value]) -> Result<Value, HostError> {
    arity("text/split", args, 2)?;
    let source = as_text("text/split", &args[0])?;
    let separator = as_text("text/split", &args[1])?;
    if separator.is_empty() {
        return Err(error("text/range", "text/split: empty separator"));
    }
    Ok(list(source.split(separator).map(text).collect()))
}

pub fn text_join(args: &[Value]) -> Result<Value, HostError> {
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

pub fn text_replace_all(args: &[Value]) -> Result<Value, HostError> {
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

pub fn text_trim(args: &[Value]) -> Result<Value, HostError> {
    arity("text/trim", args, 1)?;
    Ok(text(as_text("text/trim", &args[0])?.trim()))
}

pub fn int_to_text(args: &[Value]) -> Result<Value, HostError> {
    arity("int->text", args, 1)?;
    Ok(text(as_int("int->text", &args[0])?.to_string()))
}

pub fn text_to_int(args: &[Value]) -> Result<Value, HostError> {
    arity("text->int", args, 1)?;
    Ok(as_text("text->int", &args[0])?
        .parse::<i64>()
        .map_or(Value::Nil, Value::Int))
}

pub fn symbol_to_text(args: &[Value]) -> Result<Value, HostError> {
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

pub fn agel_read(args: &[Value]) -> Result<Value, HostError> {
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

pub fn agel_print(args: &[Value]) -> Result<Value, HostError> {
    arity("agel/print", args, 1)?;
    Ok(text(args[0].to_string()))
}

/// The text of `buffer` up to its last complete UTF-8 character (all of it
/// once the stream has ended), removed from the buffer. Invalid sequences
/// become U+FFFD.
pub fn take_text(buffer: &mut Vec<u8>, ended: bool) -> String {
    let cut = if ended {
        buffer.len()
    } else {
        complete_prefix(buffer)
    };
    let rest = buffer.split_off(cut);
    let taken = core::mem::replace(buffer, rest);
    String::from_utf8_lossy(&taken).into_owned()
}

/// The length of `bytes` without an unfinished character at its end.
#[must_use]
pub fn complete_prefix(bytes: &[u8]) -> usize {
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

/// A word with no capability beyond the host table itself.
#[must_use]
pub const fn word(name: &'static str, call: fn(&[Value]) -> Result<Value, HostError>) -> HostWord {
    HostWord {
        name,
        capability: "",
        call,
    }
}
