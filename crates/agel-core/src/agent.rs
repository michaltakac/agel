use crate::canon::{Canon, CanonError, Decoder, Encoder};
use crate::value::{Capability, Closure};
use crate::Value;
use alloc::collections::{BTreeMap, VecDeque};
use alloc::sync::Arc;
use alloc::{format, string::String, vec, vec::Vec};
use core::fmt;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TypeSpec {
    Any,
    Nil,
    Bool,
    Int,
    String,
    Symbol,
    List,
    Map,
    Agent,
    Module,
    Capability,
    Callable,
    Protocol,
}

impl TypeSpec {
    pub(crate) fn parse(name: &str) -> Option<Self> {
        Some(match name {
            "any" => Self::Any,
            "nil" => Self::Nil,
            "bool" => Self::Bool,
            "int" => Self::Int,
            "string" => Self::String,
            "symbol" => Self::Symbol,
            "list" => Self::List,
            "map" => Self::Map,
            "agent" => Self::Agent,
            "module" => Self::Module,
            "capability" => Self::Capability,
            "callable" => Self::Callable,
            "protocol" => Self::Protocol,
            _ => return None,
        })
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Any => "any",
            Self::Nil => "nil",
            Self::Bool => "bool",
            Self::Int => "int",
            Self::String => "string",
            Self::Symbol => "symbol",
            Self::List => "list",
            Self::Map => "map",
            Self::Agent => "agent",
            Self::Module => "module",
            Self::Capability => "capability",
            Self::Callable => "callable",
            Self::Protocol => "protocol",
        }
    }

    pub(crate) fn accepts(self, value: &Value) -> bool {
        match self {
            Self::Any => true,
            Self::Nil => matches!(value, Value::Nil),
            Self::Bool => matches!(value, Value::Bool(_)),
            Self::Int => matches!(value, Value::Int(_)),
            Self::String => matches!(value, Value::String(_)),
            Self::Symbol => matches!(value, Value::Symbol(_)),
            Self::List => matches!(value, Value::Nil | Value::List(_)),
            Self::Map => matches!(value, Value::Map(_)),
            Self::Agent => matches!(value, Value::Agent(_)),
            Self::Module => matches!(value, Value::Module(_)),
            Self::Capability => matches!(value, Value::Capability(_)),
            Self::Callable => matches!(value, Value::Closure(_) | Value::Builtin(_)),
            Self::Protocol => matches!(value, Value::Protocol(_)),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Protocol {
    name: String,
    messages: BTreeMap<String, Vec<TypeSpec>>,
}

impl Protocol {
    pub(crate) fn new(name: String, messages: BTreeMap<String, Vec<TypeSpec>>) -> Self {
        Self { name, messages }
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn messages(&self) -> &BTreeMap<String, Vec<TypeSpec>> {
        &self.messages
    }

    pub(crate) fn validate(&self, message: &Value) -> Result<(), String> {
        let Value::List(parts) = message else {
            return Err(format!(
                "protocol {} requires a tagged list message",
                self.name
            ));
        };
        let Some(tag_value) = parts.first() else {
            return Err(format!("protocol {} rejects an empty message", self.name));
        };
        let tag: &str = match tag_value {
            Value::Symbol(tag) => tag,
            Value::String(tag) => tag,
            _ => {
                return Err(format!(
                    "protocol {} requires a symbol or string message tag",
                    self.name
                ));
            }
        };
        let Some(types) = self.messages.get(tag) else {
            return Err(format!("protocol {} has no message named {tag}", self.name));
        };
        let payload = parts.iter().skip(1).collect::<Vec<_>>();
        if payload.len() != types.len() {
            return Err(format!(
                "protocol {} message {tag} expects {} payload value(s), got {}",
                self.name,
                types.len(),
                payload.len()
            ));
        }
        for (index, (expected, actual)) in types.iter().zip(payload).enumerate() {
            if !expected.accepts(actual) {
                return Err(format!(
                    "protocol {} message {tag} payload {} expects {}, got {actual}",
                    self.name,
                    index + 1,
                    expected.name()
                ));
            }
        }
        Ok(())
    }
}

impl fmt::Display for Protocol {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "#<protocol:{}>", self.name)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AgentStatus {
    Running,
    Stopped,
}

impl AgentStatus {
    pub fn name(self) -> &'static str {
        match self {
            Self::Running => "running",
            Self::Stopped => "stopped",
        }
    }

    pub(crate) fn parse(name: &str) -> Option<Self> {
        match name {
            "running" => Some(Self::Running),
            "stopped" => Some(Self::Stopped),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FailureAction {
    Restart,
    Stop,
    Escalate,
}

impl FailureAction {
    pub(crate) fn parse(name: &str) -> Option<Self> {
        Some(match name {
            "restart" => Self::Restart,
            "stop" => Self::Stop,
            "escalate" => Self::Escalate,
            _ => return None,
        })
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Restart => "restart",
            Self::Stop => "stop",
            Self::Escalate => "escalate",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EventKind {
    Spawned,
    MessageQueued,
    TurnStarted,
    TurnCommitted,
    TurnFailed,
    Restarted,
    Stopped,
    Escalated,
    ModelRequested,
    ModelDispatchStarted,
    ModelCompleted,
    ModelFailed,
    ModelDeliveryDropped,
}

impl EventKind {
    pub fn name(self) -> &'static str {
        match self {
            Self::Spawned => "spawned",
            Self::MessageQueued => "message-queued",
            Self::TurnStarted => "turn-started",
            Self::TurnCommitted => "turn-committed",
            Self::TurnFailed => "turn-failed",
            Self::Restarted => "restarted",
            Self::Stopped => "stopped",
            Self::Escalated => "escalated",
            Self::ModelRequested => "model-requested",
            Self::ModelDispatchStarted => "model-dispatch-started",
            Self::ModelCompleted => "model-completed",
            Self::ModelFailed => "model-failed",
            Self::ModelDeliveryDropped => "model-delivery-dropped",
        }
    }

    pub(crate) fn parse(name: &str) -> Option<Self> {
        const ALL: [EventKind; 13] = [
            EventKind::Spawned,
            EventKind::MessageQueued,
            EventKind::TurnStarted,
            EventKind::TurnCommitted,
            EventKind::TurnFailed,
            EventKind::Restarted,
            EventKind::Stopped,
            EventKind::Escalated,
            EventKind::ModelRequested,
            EventKind::ModelDispatchStarted,
            EventKind::ModelCompleted,
            EventKind::ModelFailed,
            EventKind::ModelDeliveryDropped,
        ];
        ALL.into_iter().find(|kind| kind.name() == name)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Event {
    pub sequence: u64,
    pub kind: EventKind,
    pub agent: u64,
    pub detail: Value,
}

impl Event {
    pub fn as_value(&self) -> Value {
        Value::map(vec![
            (
                Value::Symbol("sequence".into()),
                Value::Int(i64::try_from(self.sequence).unwrap_or(i64::MAX)),
            ),
            (
                Value::Symbol("kind".into()),
                Value::Symbol(self.kind.name().into()),
            ),
            (Value::Symbol("agent".into()), Value::Agent(self.agent)),
            (Value::Symbol("detail".into()), self.detail.clone()),
        ])
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Agent {
    pub name: String,
    pub mailbox: VecDeque<Value>,
    pub behavior: Option<Arc<Closure>>,
    pub heap: Value,
    pub initial_heap: Value,
    pub protocol: Option<Protocol>,
    pub supervisor: Option<u64>,
    pub failure_action: FailureAction,
    pub max_restarts: u32,
    pub restart_count: u32,
    pub status: AgentStatus,
    pub capabilities: Vec<Capability>,
}

impl Canon for TypeSpec {
    fn canon(&self, out: &mut Encoder) {
        out.text(self.name());
    }

    fn decode_inner(input: &mut Decoder<'_>) -> Result<Self, CanonError> {
        let name = input.text()?;
        match Self::parse(&name) {
            Some(spec) => Ok(spec),
            None => input.fail(format!("not a type: {name}")),
        }
    }
}

impl Canon for Protocol {
    fn canon(&self, out: &mut Encoder) {
        out.tag("protocol");
        out.text(&self.name);
        out.entries(self.messages.iter());
    }

    fn decode_inner(input: &mut Decoder<'_>) -> Result<Self, CanonError> {
        input.expect("protocol")?;
        let name = input.text()?;
        let messages = input.entries::<Vec<TypeSpec>>()?;
        Ok(Self::new(name, messages))
    }
}

impl Canon for Event {
    fn canon(&self, out: &mut Encoder) {
        out.tag("event");
        out.u64(self.sequence);
        out.text(self.kind.name());
        out.u64(self.agent);
        self.detail.canon(out);
    }

    fn decode_inner(input: &mut Decoder<'_>) -> Result<Self, CanonError> {
        input.expect("event")?;
        let sequence = input.u64()?;
        let kind = input.text()?;
        let Some(kind) = EventKind::parse(&kind) else {
            return input.fail(format!("not an event kind: {kind}"));
        };
        Ok(Self {
            sequence,
            kind,
            agent: input.u64()?,
            detail: Value::decode(input)?,
        })
    }
}

impl Canon for Agent {
    fn canon(&self, out: &mut Encoder) {
        out.tag("agent");
        out.text(&self.name);
        out.items(self.mailbox.iter());
        out.option(self.behavior.as_deref());
        self.heap.canon(out);
        self.initial_heap.canon(out);
        out.option(self.protocol.as_ref());
        match self.supervisor {
            Some(id) => out.u64(id),
            None => out.none(),
        }
        out.text(self.failure_action.name());
        out.u64(u64::from(self.max_restarts));
        out.u64(u64::from(self.restart_count));
        out.text(self.status.name());
        out.items(self.capabilities.iter());
    }

    fn decode_inner(input: &mut Decoder<'_>) -> Result<Self, CanonError> {
        input.expect("agent")?;
        let name = input.text()?;
        let mailbox = VecDeque::from(input.items::<Value>()?);
        let behavior = input.option::<Closure>()?.map(Arc::new);
        let heap = Value::decode(input)?;
        let initial_heap = Value::decode(input)?;
        let protocol = input.option()?;
        let supervisor = if input.none() {
            None
        } else {
            Some(input.u64()?)
        };
        let action = input.text()?;
        let Some(failure_action) = FailureAction::parse(&action) else {
            return input.fail(format!("not a failure policy: {action}"));
        };
        let max_restarts = u32::try_from(input.u64()?).unwrap_or(u32::MAX);
        let restart_count = u32::try_from(input.u64()?).unwrap_or(u32::MAX);
        let status = input.text()?;
        let Some(status) = AgentStatus::parse(&status) else {
            return input.fail(format!("not an agent status: {status}"));
        };
        Ok(Self {
            name,
            mailbox,
            behavior,
            heap,
            initial_heap,
            protocol,
            supervisor,
            failure_action,
            max_restarts,
            restart_count,
            status,
            capabilities: input.items()?,
        })
    }
}
