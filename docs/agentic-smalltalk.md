# Agentic Smalltalk: a direction for Agel's language and application layer

This document steps back from the OS and the benchmark work and asks what
Agel's language should become. The proposal: an **agentic Smalltalk**.
Message passing between durable, supervised agents is the object model.
The image is a crash-safe store that agents can change themselves. The
environment that people and agents use to change the system is made of the
same objects it changes. The language stays a Lisp, written in Rust, and
moves toward self-hosting.

It is a design document, not a record of what runs. What exists today is
marked **has**; everything else is a proposal. Earlier research this builds on:
[`research/smalltalk-lisp.md`](research/smalltalk-lisp.md),
[`research/realtalk-live-systems.md`](research/realtalk-live-systems.md),
[`research/ai-native-rust-selfhosting.md`](research/ai-native-rust-selfhosting.md)
and the decisions drawn from them in
[`research/decisions-2026-09.md`](research/decisions-2026-09.md).

## 1. The thesis

Alan Kay has said more than once that "object-oriented" was the wrong name.
The big idea was messaging. What an object is matters less than how it talks to
others. The industry took classes, inheritance and getters from Smalltalk and
left behind three things: messages as the only interface, a live system you
change from inside, and late binding of everything.

Agents make those three ideas necessary rather than optional:

- **An agent is an object you cannot inline.** It has private state, a mailbox,
  and behaviour that may be code, a model call, or a person. You can only send
  it messages. This is Kay's object, with the "biological cell" analogy taken
  literally.
- **Agents change the system while it runs.** A coding agent that writes a tool
  and uses it in the same conversation is doing what a Smalltalk programmer
  does in the debugger. Ultimate does this today in TypeScript. The work is to
  make it the language's normal mode, with recovery built in.
- **Late binding is how a running agent picks up new code.** If a conversation
  stores names rather than code, as Pi Durable's do, a hot swap reaches it at
  the next send. That is Smalltalk's method lookup.

What the 1970s systems lacked, and agents need, is **durability and authority**.
An agent runs for hours, calls a paid model, pushes to git, and can crash in
the middle. A Smalltalk image saved a snapshot when you asked it to; an agent
image must commit every step before it shows the step, know which effects can
be rerun, and refuse an effect its sender has no authority for. Agel already
has most of the authority half (capabilities, transactional turns, the judged
gate). Pi Durable and Durable Actors show the durability half.

So the one-line version: **Smalltalk's messaging and liveness, Erlang's
supervision, Pi Durable's commit-before-show, seL4's capabilities, in a Lisp
that can rewrite itself.**

## 2. What Agel already has

Agel has more of this than its framing as "a Lisp and an OS" suggests.

| Smalltalk / actor idea | Agel today (**has**) | Gap |
| --- | --- | --- |
| Objects with private state | Agents with isolated heaps; a behaviour cannot read another heap ([`agent-runtime.md`](agent-runtime.md)) | Agents are created with `spawn`, not addressed by a durable id |
| Messages as the only interface | Typed protocols; `send` of tagged lists; `system/*` tags reserved | Only one-way `send`; no request/reply, no futures, no selector dispatch (a behaviour is one closure) |
| `doesNotUnderstand:` | Invalid messages are rejected before the mailbox | No hook that lets a receiver handle, or learn, an unknown message |
| Live image | Event-sourced world, snapshots, canonical world files, A/B promotion | Snapshot-on-request, not commit-per-step of long-running work |
| Debug and continue | Conditions with restarts (`with-handler`, `with-restart`) | Restarts are not surfaced to an inspector or an agent as choices |
| Changing code while it runs | The judged gate: propose, replay cases, activate, revert ([`live-runtime.md`](live-runtime.md)) | Gate is per form or program; no "every send binds late" rule across agents |
| Reflection | Metacircular evaluator in Agel; closures as inspectable data ([`agel-in-agel.md`](agel-in-agel.md)) | Most of the runtime is still Rust |
| Supervision | `restart` / `stop` / `escalate`, supervisor trees | Fine as is |
| Authority | Capabilities cannot be minted by source; host words gated by kind | Fine as is; extend to every new primitive below |
| Determinism and replay | Replay from snapshot plus input log, model completions journalled | Covers the world; not yet long-running tasks with sleeps and external effects |

The language core is sound. What it lacks is the **object model on top**:
durable identity, request/reply, method dispatch, the unknown-message hook,
and a durable task model for work that outlives one turn.

## 3. What each reference system contributes

### Pi — the minimal harness

[Pi](https://github.com/earendil-works/pi) is a small coding-agent harness that
deliberately ships without sub-agents or plan mode: "ask Pi to build what you
want". Extensions, skills, prompt templates and themes are the customisation
points, packaged and shared. Its **code mode** has the model write a JavaScript
function body that runs in a QuickJS sandbox, where only injected functions
reach the host. Agel's equivalent is natural: the model writes Agel, and the
capabilities it holds are the only functions that reach anything.

Take: a minimal core, capability-scoped code mode as the main tool, and
packaging for extensions.

### Pi Durable — commit before you show

[Pi Durable](https://github.com/earendil-works/pi/blob/main/packages/durable/README.md)
([announcement](https://earendil.com/posts/pi-durable/)) is the durability model
Agel should copy most directly. Its core is about 15,000 lines, small enough
that an agent can read all of it.

- **One line of atomic commits.** Entries, typed JSON documents and new tasks
  are written together or not at all, and nothing is shown before its commit is
  stored. Agel's transactional turn already has this shape; it needs to extend
  to work that spans many turns.
- **Tasks are checkpointed state machines.** A task has named phases. A phase
  reruns from its top after a crash, so anything needed later goes in the
  checkpoint. There is no sleep in the middle of a phase: a phase ends asleep
  (`sleepUntil`, or waiting on a signal) and the next phase starts on waking.
  This is a continuation made explicit and durable, without general
  continuations in the language. It is the same move as Agel's
  [fixed points](agentic-fixed-points.md), where each continuation is a message.
- **Replay safety is declared.** A tool marked `replay: "safe"` reruns after a
  crash; any other interrupted tool reports "interrupted" to the model. External
  effects are durable tasks that run at least once and must be idempotent by key.
  Submissions carry a `requestId` so a retry finds the original.
- **Journalled code mode.** A script interrupted by a restart reruns from its
  start, receives the recorded results of its earlier nested calls in order, and
  continues live. If the rerun takes a different path, it fails rather than
  diverging. This is exactly Agel's deterministic replay, applied to a script
  instead of a world.
- **Crash loops end.** Each task counts the restarts that cut it off; past a
  limit it ends faulted instead of crashing the process forever.
- **Hot swap by name.** Installing an extension under an existing name replaces
  it; in-flight calls finish on the old code, the next call uses the new code.
  Conversations store extension names, not code.
- **An ownership tree.** Every task has an owner (its conversation or another
  task). A subagent is a conversation owned by a tool call. Aborting a parent
  cleans up its children. This is a supervision tree for work rather than for
  processes.

Its sibling package, **Chord**, is the most Smalltalk-like piece of the Pi
monorepo: applications built from *objects* that live across processes (a
server, workers, browser tabs), described by runtime contracts, reached only
through live *references*, holding documents written in transactions, and
**reloaded in place**, rolled out host by host, while data, connections and
running work survive.

Take: tasks with phases and durable sleeps; declared replay safety; effect
tasks idempotent by key; journalled scripts; restart limits; references instead
of objects; reload by name.

### Ultimate — an agent that specialises itself

[Ultimate](https://github.com/HazAT/ultimate) is Pi's coding agent in a web UI,
built on Pi Durable, that you shape for a project by asking it to change itself.
It is the nearest working thing to what this document describes, written in
TypeScript.

- **Layered customisation.** Extensions, agents and skills are looked up in the
  clone, then `~/.ultimate/`, then the project's `.ultimate/`; later names win.
  The project layer is committed with the repository, so everyone gets the same
  specialised agent. Running a project's layer needs consent once, because it
  runs code. This is a Smalltalk change set, or an Emacs init file, made safe
  to share.
- **Core swap with rollback.** Changes to `web/`, `extensions/` and `agents/`
  reload live. A change to the core asks the supervisor to type-check and prepare
  a new child process. The old one keeps serving until the new one is ready, and
  a stalled handover rolls back. The database is backed up before a new core can
  migrate it.
- **A forest of conversation trees.** A project root holds memory and never runs
  turns. Branches do the work, each run by a coordinator. Subagents handle
  bounded execution. A **lander**, a non-AI program, runs the project's checks
  and is the only way onto main.
- **Surfaces.** A surface is a full-screen app made of extensions, with the agent
  docked beside it. The agent can build a new surface while you watch.
- **Introspection in code mode.** `ultimate.extensions()`, `catalogue()`,
  `entries()`, `search()`: the agent reads the running system, not a description
  of it.

Take: the clone → user → project layering; candidate core in a separate process
with type-check and rollback; a non-AI lander as the gate to main; surfaces as
apps made of the same parts as the agent; introspection as an API.

### Durable Actors — virtual actors with their own storage

[Durable Actors](https://github.com/TerseAI/durable-actors) (Terse) is an
open-source alternative to Cloudflare Durable Objects, with a Rust runtime of
about 48,000 lines. A control plane owns placement and leases. Regional sandbox
hosts run actors, and per-actor state is replicated to object storage.

- **Addressed by id, activated on demand.** You never create an actor. You call
  `ChatHistory("lobby")`, and the runtime finds or wakes it. Identity is a name,
  so it survives restarts, moves between hosts, and hibernation.
- **One call at a time, by default.** Method calls, socket events and alarms
  share one queue, and a call holds the actor across `await`. Two clients
  updating the same state never overlap, so no locks are needed. A method marked
  `@Interleave` lets others run while it waits, and then transactions are
  refused in that class, because an overlapping call may already have seen the
  writes a rollback would undo.
- **State is declared.** `@Persisted` fields are saved on assignment;
  `@Ephemeral` ones are lost on hibernation; each actor has its own SQLite
  database with nested transactions.
- **State is published.** `@Emittable` fields go to every connected client as a
  full state on connect and as diffs after each successful call. This turns
  every actor into a live model a UI can bind to.
- **One alarm per actor**, retried with backoff and required to be idempotent.
- **Typed clients are generated** from the actor classes.

Take: durable names and on-demand activation; serialised turns as the default
with interleaving as an explicit, transaction-incompatible opt-in; declared
persisted/ephemeral fields; emitted state as the UI binding; alarms.

### The Smalltalk, Lisp Machine and Realtalk lineage

The older systems contribute mechanisms rather than architectures. The ones
worth adopting, with what each becomes in Agel (sources at the end):

| Mechanism | Source | In Agel |
| --- | --- | --- |
| Messaging is the idea; design the space *between* objects | Kay, squeak-dev 1998; *Early History of Smalltalk* | Protocols and the send path are the architecture (4.1, 4.2) |
| No global namespace; a module gets its dependencies as parameters | Newspeak, *Modules as Objects* | Agent names resolve only through a namespace capability (4.1) |
| `doesNotUnderstand:` and writing the method in the debugger | Smalltalk-80, Squeak, Pharo | The unknown-message hook (4.3) |
| Worlds: run code in a child world, then commit or discard | Warth, Ohshima, Kaehler, Kay, ECOOP 2011 | Worlds as values (4.6) |
| Conditions with restarts, chosen by a handler or a person | Genera, Common Lisp | **Has**; surfaced to agents and the inspector (4.9) |
| Supervision trees, two live code versions during reload | Erlang/OTP | **Has** supervision; reload by name (4.7) |
| Claim / Wish / When, with automatic retraction when a match goes away | Realtalk, Folk Computer | Claims and provenance (4.8) |
| Output remembers its object; old output is valid input | Genera presentations, CLIM | Presentations (4.9) |
| Each object defines its own inspector views | Glamorous Toolkit | Moldable views (4.9) |
| UI elements are live objects you grab and edit | Self and Squeak Morphic, Lively | The application layer (4.10) |
| Replicated computation from a timestamped event stream | Croquet / TeaTime | Later: references across machines (4.6) |
| Typed holes: an incomplete program still has meaning | Hazel (OOPSLA 2024) | The hole's protocol and cases are the model's prompt (4.3) |
| DWIM repairs a failed call but asks first | Interlisp-D | The etiquette of the unknown-message hook (4.3) |
| Small problem-oriented languages keep a system readable | VPRI STEPS (OMeta, Nile) | Keep each layer small enough for an agent to read whole |
| Definitions named by content hash | Unison | Later: content-addressed method versions |

Two facts about Realtalk are worth stating precisely, because much written about
it is reconstruction. Dynamicland has not published its internals. What its own
pages confirm: the system is fully reactive (rules match and unmatch, with side
effects tied to that), drivers are ordinary pages, every page is hot-swappable,
and Realtalk represents itself. In a 2021 email Bret Victor describes
statements that last one tick for events, `Remember … until seen` for delivery
between areas that run asynchronously, and says the model feels very different
from message sending. Folk Computer is the open reimplementation to read for
exact semantics: `Claim`, `Wish`, `When` with joins, negation and collection;
statements made in a `When` body are retracted when its match goes away;
`Hold!` for explicit state.

Recent work points the same way. Ink & Switch's
[*Malleable Software*](https://www.inkandswitch.com/essay/malleable-software/)
essay (2025) warns that AI-generated throwaway apps are no substitute for an
environment that is itself malleable. Pharo now has agents working inside the
live image (ChatPharo, an MCP server for a running image). Common Lisp MCP
servers show the risk: one gives the client full system privileges through
`repl-eval`. That is the ambient authority Newspeak and Agel's capabilities
avoid.

## 4. The design

### 4.1 Everything is an agent with a name

An Agel object is an agent. It has a **durable name** (a path such as
`project/chat/lobby` or a content hash for anonymous ones), a protocol, a heap,
and a behaviour. Sending to a name activates the agent if it is asleep, as
Durable Actors does. `spawn` remains for anonymous, short-lived agents.

```lisp
(defagent chat-history
  (protocol (post string) (history) (subscribe agent))
  (persisted messages '())
  (ephemeral watchers '())

  (method (post text)
    (set! messages (append messages (list (dict 'role 'user 'text text))))
    (emit 'messages messages))

  (method (history) messages))

(send (agent 'chat-history "lobby") '(post "hello"))
(ask  (agent 'chat-history "lobby") '(history))   ; => a reply, see 4.2
```

`defagent` is a macro over what exists: a protocol, a behaviour closure and an
initial heap. `method` clauses compile to a dispatch table in the heap, keyed
by selector. Dispatch looks up the selector **at each message**, never at
definition, so replacing a method takes effect at the next send. `set!` inside
a method is sugar for returning a new heap; the turn's atomic heap replacement
is unchanged. `persisted` fields are written with the turn's commit;
`ephemeral` ones are rebuilt on activation.

Names are not authority. `(agent 'chat-history "lobby")` resolves through a
**namespace capability** the caller holds, the way Agel's POSIX paths already
do. A name outside that namespace is unreachable however it is spelled. This
is Newspeak's rule (no global namespace, dependencies arrive as parameters)
applied to agents, and it keeps model-written code from reaching anything it
was not handed.

Rust's job here is small: the name → agent table, activation, and the store.

### 4.2 Requests, replies and futures

Today `send` is one-way. Add `ask`, which sends a message with a reply slot and
returns a **promise**: a value the sender can wait on in a later turn, never in
the middle of one, because a turn is a transaction. Waiting ends the current
phase and resumes the next one with the answer, as a Pi Durable task does.
E's and Newspeak's eventual sends are the model; the promise is the reply
capability, so only the receiver can resolve it.

The reply goes through the same mailbox and the same protocol checks as any
message. A deadline is part of the request, and a missed deadline resolves the
promise with a condition.

### 4.3 The unknown-message hook

Smalltalk's `doesNotUnderstand:` is the most important hook for an agentic
language. In Squeak, an unknown message opens the debugger, the programmer
writes the method there, and execution continues. Agel can make the model that
programmer:

```lisp
(on-unknown (self selector args)
  (propose-method self selector args
    (judge-with 'project/reviewer)
    (cases-from 'project/recorded-traffic)))
```

The receiver gets the unknown message as data. It may answer it, reject it, or
propose a method. A proposal goes through the **existing judged gate**: source,
recorded cases replayed against a candidate world, activation only if they pass,
the earlier version kept for revert. The message that triggered it waits as a
parked request until the method is activated or refused. Nothing about this is
new authority: proposing code needs a capability, as it does today.

The prompt is the hole, as in Hazel: the protocol entry for the selector, the
receiver's heap shape, its neighbouring methods and the recorded cases. The
etiquette is Interlisp's DWIM: a repair that changes behaviour others depend on
asks first, by parking the request with a person or a reviewer agent.

This is how "write code in the debugger" becomes an agent's normal loop, and
how a system grows methods from traffic it actually receives.

### 4.4 Methods that are code, judgments or people

A method body can be:

- **Code**: an Agel closure. Deterministic, metered by fuel.
- **A judgment**: a typed model call (System One / Jev style, [`system-one.md`](system-one.md)),
  declared with an input and output schema. The completion is journalled, so
  replay never calls the model.
- **A person**: a parked request shown to a human with authority, answered as
  a reply (the verified-human class in `agel-interaction`).

The sender cannot tell which. The protocol is the contract, and an agent can
replace a judgment with code once enough answers are recorded, through the same
gate. Moving a method from a model to code is a normal code change.

### 4.5 Durable tasks

Work that spans turns is a **task**: a named state machine whose phases are
Agel functions. Each phase ends by committing one of: the next phase and its
checkpoint, a sleep until a time or signal, a wait on promises, or a terminal
result. A phase reruns from its top after a crash. This is Pi Durable's model,
and in Agel it is a library over agents and messages, not a new evaluator
feature.

Effects declare their replay class:

- `read-only`: rerun freely.
- `safe-to-rerun` with a stated reason, as Ultimate requires in code.
- `effect`: an at-least-once task, idempotent by its key (the task id), with
  its outcome written in the task's terminal commit.

Anything undeclared is reported as interrupted after a crash, never rerun.
A restart limit per task ends crash loops. Alarms (one per agent, idempotent,
with backoff) are a task that sleeps.

### 4.6 The image is a store, and worlds are values

Agel's world is already event-sourced and transactional. The proposal makes
the store the image: every committed turn, task phase and document change is
appended, and an agent's state is rebuilt from its last snapshot plus its log.
Hibernation is dropping the in-memory copy.

Two more things become first-class values:

- **Worlds.** A speculative copy of part of the system, as in Warth and Kay's
  *Worlds*: make a world, run sends in it, inspect what changed, then commit it
  or throw it away. Agel's transaction and candidate-world machinery already
  does this internally; exposing it lets an agent try a change against live
  state without touching the original. Cheap worlds need the persistent,
  structurally shared collections the roadmap lists as open.
- **References.** As in Chord, a holder gets a reference, never the agent. A
  reference works the same locally and across a link to another machine, and it
  carries the capability to send.

### 4.7 Layers and live reload

Code is organised as layers that overlay each other by name, after Ultimate:

```
core (Rust + Agel kernel library)  →  system  →  user  →  project  →  conversation
```

A later layer can add or replace a module, a protocol, a method or an agent
definition. The project layer is committed with the repository and needs
consent to run. Reload replaces a definition under its name: in-flight turns
finish on the old version and the next send binds to the new one. A change that
touches the core (the Rust runtime, or the Agel kernel library it boots) is
built as a candidate process, checked, given the store after a backup, and
rolled back if the handover stalls. This is Ultimate's core swap and Agel's
existing A/B promotion.

### 4.8 Claims, wishes and provenance

Decision 7 in [`research/decisions-2026-09.md`](research/decisions-2026-09.md)
already names provenance as Agel's clearest gap. In this design it is the
second coordination style beside direct messages. An agent can **claim** a fact
(with its evidence), **wish** for a state, and register **when** rules over the
claim set. The store answers "who currently claims this, since when, on what
evidence" as a query. Rules are re-evaluated on commit, not per frame.
Following Folk, a claim made inside a `when` body is retracted when the match
that produced it goes away, so derived facts clean themselves up. Explicit,
lasting state is a separate `hold`. Events are claims that last one commit, and
delivery to an agent that may be asleep uses Victor's "remember until seen":
the sender keeps the claim until the receiver acknowledges it.

Messages suit requests between known parties. Claims suit facts many agents
read and few write, such as which test is failing, which file a branch changed,
or what the user is looking at. Ultimate's `note` and `notify` across
conversations are an ad hoc version of this.

### 4.9 The environment is made of the same objects

A Smalltalk environment is not a separate IDE: the browser, inspector and
debugger are objects in the image, and you can change them while you use them.
Agel's environment should work the same way, for people and agents alike:

- **Inspector**: any agent shows its protocol, heap, mailbox, methods with their
  versions and judge records, persisted fields, and the claims it holds.
- **Debugger**: a failed turn shows its condition and the restarts available.
  A person or an agent picks one, or edits the method and retries the turn.
- **Presentations**, from Genera: anything shown on screen remembers the object
  it came from. Clicking a value in a transcript opens its inspector; an agent
  reading the screen gets objects, not pixels.
- **Moldable views**, from Glamorous Toolkit: an agent definition can add its
  own inspector views (a chat agent shows its transcript, a task its phase
  history). Views are methods, so agents can add them too.
- **Surfaces**, from Ultimate: an application is a set of agents with a UI,
  with the coding agent docked beside it.

Code mode is the agent's version of the same environment: an agent reads the
running system through `(agents)`, `(protocol-of a)`, `(methods-of a)`,
`(claims 'pattern)` and `(history a)`, gated by capabilities.

### 4.10 The application layer

The question was whether to build the application layer on
[Dioxus](https://dioxuslabs.com) through Rust bindings. The answer is to use
part of its stack, not its VirtualDom.

**Why not drive Dioxus's VirtualDom from Agel.** Its templates are compile-time
data: `Template` holds `&'static` node and path arrays, and tags are
`&'static str`. Building them at runtime means leaking memory, which is what
Dioxus's own hot-reload helpers do. Components, hooks, signals and event
listeners are Rust closures, so Agel would need a trampoline for each and two
reactivity systems kept in sync. The model is also wrong for a live system: a
VirtualDom re-renders a function of state and diffs it, so an inspector would
show generated nodes rather than the object you built. Subsecond hot-patching
patches Rust code, which an interpreted language does not need. And the API is
moving: 0.8 is in alpha and renamed and rewrote the core crates. No project was
found that binds Dioxus from a scripting language.

**What to do instead.** Keep the UI as live Agel objects, a retained scene
graph in the Morphic style, and have a small Rust shim apply a flat stream of
operations to the platform's renderer. The op stream is modelled on Dioxus's
own `Mutation` enum, which is the part of Dioxus worth copying.

| Platform | Backend |
| --- | --- |
| Desktop and Android | [Blitz](https://github.com/DioxusLabs/blitz) without Dioxus: Stylo, Taffy and Parley, drawn with Vello. `blitz_dom::DocumentMutator` is already an imperative, id-based DOM API (create element, set attribute and style, insert, remove, flush). An `AgelDocument` would sit beside `DioxusDocument` and `HtmlDocument`. |
| Web (wasm) | The browser DOM through `web-sys`, same op set |
| Agel OS | The existing painter, with Taffy for layout. Stylo and a windowing stack do not fit the kernel size budget or `no_std`, so the OS needs its own renderer whatever the hosted platforms use. |

The shim stays around twenty primitives, with handles as integers:

```lisp
(ui/create tag attrs)  (ui/text string)      ; => node id
(ui/set! id attr value) (ui/style! id prop value)
(ui/insert! parent id before) (ui/remove! id)
(ui/listen! id event)  (ui/unlisten! id event)
(ui/layout id)         (ui/hit x y)          ; for halos and inspection
(ui/flush!)            (ui/frame)            ; => queued events as data
(ui/canvas id) + draw ops                    ; custom morphs
```

Events come back as data (`(click 42 x y mods)`), pulled by the UI agent each
frame. No Rust closure holds an Agel value, which removes the collector and
lifetime problems at the boundary, makes UI input replayable, and lets an agent
read and inject events the same way a person does. A morph is an agent; editing
one from the inspector is an ordinary send that ends in `ui/set!`. Durable
Actors' `@Emittable` gives the binding: a surface subscribes to an agent's
emitted fields and receives diffs after each committed turn.

Keep to a CSS subset (flexbox, grid, colour, borders, text) so the three
backends agree, and test it with per-backend screenshots. Glamorous Toolkit
(scene graph in Smalltalk, native code only rasterises through Skia), HumbleUI
in Clojure and the Lively Kernel on the DOM are precedents for this split.

Risks: Blitz is beta, with CSS gaps and no confirmed iOS support (Dioxus
desktop's webview can serve as a fallback renderer behind the same op
protocol). Text input and IME are the hardest part on mobile and bare metal.
Ops should be batched per flush to keep the boundary cheap. If polished widgets
are needed sooner than this can deliver, Slint's runtime interpreter is the
production-ready fallback, at the cost of recompiling whole components from
source rather than editing live nodes.

### 4.11 Surface syntax

S-expressions stay the canonical form: the evaluator, the image, the judged
gate, replay and macros all work on them. People and agents can read and write
an indented notation instead, which reads into exactly the same forms
(`agel_core::read_surface`, `print_surface`, `print_lisp`;
`agel-cli --surface`, `--to-surface FILE`, `--to-lisp FILE`).

```text
module(agel/result):
  export(ok, err, ok?, err?, value, error, unwrap-or)
  def ok(value): list('ok, value)
  def value(result):
    if ok?(result): car(cdr(result))
    else: signal('result/not-ok, "cannot take value from error", result)
```

One generic rule, `head(a, b)` for `(head a b)`, covers every form. `def`,
`fn`, `let`, `if`/`elif`/`else`, the six infix operators and indented blocks are
printed only when a form matches them exactly, and quoted data stays in Lisp
notation (`'(add int)`). This makes the round trip provable:
`crates/agel-core/tests/surface_corpus.rs` prints all 126 `.agel` files in the
repository (1,499 top-level forms) in both notations and reads each back to
identical forms. Comments are not forms, so a converted file loses them.

**What it does to token cost, measured.** The September guess was that
Lisp's parentheses are the cost. On the whole standard library, with
comments stripped from both sides and OpenAI's o200k tokenizer as a proxy
for Claude's:

| Notation | Tokens |
| --- | --- |
| Lisp, as written | 78,613 |
| Surface, `f(a, b)` | 77,892 (−0.9%) |
| Surface without commas, `f(a b)` | 71,013 (−9.7%) |

Parentheses do not go away in call notation: `(car x)` becomes `car(x)`, with
the same open and close, and each comma is a token of its own where Lisp's
separating space merges into the next word. A hand-written sample using
`agent ChatHistory:` and method syntax measured 32% fewer tokens, but real
library code is mostly calls and names. So the notation is worth having for
readability, but syntax is not where the token cost is. The larger levers
are reading and editing by definition rather than by file (4.9), code mode,
short views of objects, and judgments by small typed models.

## 5. Rust, C and assembly, and the path to self-hosting

Decision 8 in the September research still holds: Rust's permanent set is
hardware bring-up, memory protection, the loader and the collector. For the
hosted system it adds the store, the network links and the UI shim. Everything
in section 4 is written in Agel over a small set of Rust primitives:

| Rust primitive | Used for |
| --- | --- |
| Name table and activation | 4.1 |
| Append-only store with snapshots | 4.5, 4.6 |
| Timers and signals delivered as messages | 4.5 |
| Links between processes and machines | 4.6 references |
| Model and effect brokers behind capabilities (exist) | 4.4, 4.5 |
| UI op buffer and event queue | 4.10 |

Self-hosting follows the existing plan: Agel Slang for the evaluator, the
backend written in Agel, and three-way digest equality as the proof at each
step. The measure is Rust's shrinking share of the runtime, not zero Rust.
C and assembly stay where they are today (boot, context switch, a few kernel
paths).

### A second seed in Nim

Rust stays the host. A second, independent seed written in Nim
([`seeds/nim`](../seeds/nim/README.md)) keeps the language defined by its
behaviour rather than by one implementation. Both seeds run the corpus in
[`conformance/core`](../conformance/core): transactions with the values,
step counts and condition kinds an implementation must produce. The Nim seed
matches the Rust runtime on all of it, including programs of tens of thousands
of steps and an exhausted fuel budget. The corpus therefore also specifies the
fuel model that compiled tiers must keep. It covers only the core language
for now. Macros, modules, agents and the surface reader come next, and each
one extends the corpus first.

Performance comes from the same places it does in good Smalltalks: a fast
send path, compiled methods, and avoiding copies. Selector dispatch through a
heap map is the first thing to measure. Caching the lookup per agent, with
invalidation when a method is replaced, is the cheap fix. Inline caches and a
JIT remain out of scope (decision 2), since their triggers fight replay.

## 6. A staged plan

Each stage ends in something runnable and checked, in the project's usual
style: one release per milestone, with a test that proves it.

1. **Object model in the hosted runtime.** `defagent`, selector dispatch, late
   binding on each send, `ask` with promises and deadlines. Proof: a counter and
   a chat agent whose method is replaced while messages are queued, with old
   turns finishing on the old code.
2. **Durable names and the store.** Name table, activation, persisted and
   ephemeral fields, hibernation. Proof: kill the process mid-run, reopen, and
   the agents continue from their last commit with the same answers as an
   uninterrupted run.
3. **Durable tasks.** Phases, sleeps, signals, declared replay classes, effect
   tasks idempotent by key, restart limits. Proof: Pi Durable's crash tests,
   reimplemented: a model call interrupted mid-stream, an effect run exactly
   once after a crash during its commit, a crash loop ending faulted.
4. **The unknown-message hook.** `on-unknown`, parked requests, proposals
   through the judged gate. Proof: an agent receives a message it has no method
   for, a model proposes one, recorded cases pass, the parked request is
   answered, and revert restores the earlier behaviour.
5. **Inspector and debugger as agents.** The REPL first: `:inspect`,
   `:restarts`, retry after editing a method. Proof: a failed turn repaired and
   retried from the REPL without restarting anything.
6. **The UI shim and one surface.** The op protocol, the Blitz backend on the
   desktop, the existing painter on the OS. Proof: a morph changed from the
   REPL repaints on both backends, and a screenshot test compares them.
7. **Claims and provenance.** The claim store with `when` rules on commit.
   Proof: "who claims this" answered by query and matched against the event log.
8. **Layers and core swap.** Clone → user → project overlay, consent for a
   project layer, candidate core with rollback. Proof: a project layer adds a
   tool, and a deliberately broken core candidate is rolled back while
   conversations keep running.

Stages 1–4 are the language. They can run on the hosted runtime without touching
the kernel, and the OS adopts each one once it is proven there.

## 7. What not to do

- **Don't add classes and inheritance.** Protocols and delegation are enough,
  and inheritance is what the industry took from Smalltalk instead of messaging.
  Shared behaviour is a module or a delegate agent.
- **Don't let a turn block on a reply.** A turn is a transaction. Waiting ends
  the phase.
- **Don't make agents share mutable state.** Interleaving is opt-in per method
  and gives up transactions, as in Durable Actors.
- **Don't bind the UI to Dioxus's VirtualDom.** See 4.10.
- **Don't keep Rust closures that hold Agel values.** Events cross the boundary
  as data.
- **Don't trade replay for speed.** Every optimisation trigger has to be part of
  the replayable state, or it stays out.

## Sources

Systems read from source for this document (shallow clones, December 2026):
[Pi and Pi Durable](https://github.com/earendil-works/pi) (`packages/durable`,
`packages/chord`), [Ultimate](https://github.com/HazAT/ultimate) (`README.md`,
`docs/durability.md`, `docs/running.md`, `extensions/self`, `extensions/codemode`),
[Durable Actors](https://github.com/TerseAI/durable-actors) (`README.md`,
`CONTEXT.md`, `docs/reference/typescript-guide.md`). Posts:
[Pi Durable](https://earendil.com/posts/pi-durable/),
[Ultimate](https://danielgriesser.com/ultimate/).

Lineage, gathered by a research agent and checked against fetched pages unless
marked otherwise:

- Kay, squeak-dev, 10 October 1998: <https://lists.squeakfoundation.org/pipermail/squeak-dev/1998-October/017019.html>
- Kay, *The Early History of Smalltalk*: <https://worrydream.com/EarlyHistoryOfSmalltalk/> (not re-fetched)
- Bracha et al., *Modules as Objects in Newspeak*: <https://bracha.org/newspeak-modules.pdf>
- Warth, Ohshima, Kaehler, Kay, *Worlds: Controlling the Scope of Side Effects*: <https://doi.org/10.1007/978-3-642-22655-7_9>
- VPRI STEPS final report: <http://www.vpri.org/pdf/tr2012001_steps.pdf> (not re-fetched)
- Hölzle, Chambers, Ungar, polymorphic inline caches: <https://bibliography.selflanguage.org/pics.html> (not re-fetched)
- Dynamicland FAQ, 2022 progress report, March 2021 email: <https://dynamicland.org/2024/FAQ/>, <https://dynamicland.org/2022/Progress_report/>, <https://dynamicland.org/archived-emails/2021/03/email-DL2021-03-67db2f.html>
- Folk Computer: <https://github.com/FolkComputer/folk>, <https://folk.computer/newsletters/2025-09>
- Common Lisp conditions: <https://www.lispworks.com/documentation/HyperSpec/Body/09_a.htm>; agents driving the debugger: <https://codeberg.org/gty/mcp-allegro-cl>
- Interlisp / Medley: <https://interlisp.org> (not re-fetched)
- Chiş et al., the moldable inspector: <https://scg.unibe.ch/archive/papers/Chis15a-MoldableInspector.pdf>
- Blinn, Li, Kim, Omar, typed holes as LLM context: <https://arxiv.org/abs/2409.00921>
- Ink & Switch, *Malleable Software*: <https://www.inkandswitch.com/essay/malleable-software/>
- ChatPharo: <https://pharo-llm.github.io/chatpharo>
- Unison: <https://www.unison-lang.org/docs/the-big-idea/> (not re-fetched)

Application layer:

- Dioxus releases: <https://github.com/DioxusLabs/dioxus/releases>; `Template` and `Mutation` source in `dioxus-core` on docs.rs
- Blitz: <https://github.com/DioxusLabs/blitz>; `DocumentMutator`: <https://docs.rs/blitz-dom/latest/blitz_dom/struct.DocumentMutator.html>
- Slint interpreter: <https://docs.rs/slint-interpreter/>
- Linebender (Xilem, Masonry, Vello, Parley): <https://linebender.org/blog/tmil-25/>

No primary source was found for Alan Kay's views on LLMs, so none is cited.
