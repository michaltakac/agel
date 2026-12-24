# UltimateAgel

`ultimate/` is a rewrite of the core of [Ultimate](https://github.com/HazAT/ultimate)
(a TypeScript coding-agent harness) in Agel. It runs on either Agel host,
Rust (`crates/agel-host`) or Nim (`seeds/nim`), through the
[host contract](host-contract.md). Node is not involved at any point.

```sh
cargo build --release -p agel-host
ultimate/ultimate web --project .                        # the browser UI, Rust host
ultimate/ultimate-supervised web --project .             # the same, with core and host swap and rollback
AGEL_HOST="seeds/nim/agel host" ultimate/ultimate web    # the same on Nim
ultimate/ultimate serve --project .                      # interactive, Rust host
AGEL_HOST="seeds/nim/agel host" ultimate/ultimate serve  # the same on Nim
ultimate/ultimate-supervised serve                       # with core swap and rollback
ultimate/ultimate run --provider claude-code --model haiku --input "..."
```

## What it does

- **Journal.** Every change is one record, `(seq kind ...)`, appended and
  flushed to the drive before it is shown or applied. Boot replays the
  records. `agel/read` has no map literal, so a record that holds a map
  writes each one as `(agel-map k v ...)` and replay turns it back into a
  map. A torn last line (a crash in the middle of a write) is cut off.
  A crash at any point resumes from the last record. A tool call left
  unanswered by a crash is rerun if it is replay-safe (`read`, `memory`);
  any other is answered "interrupted" so the model checks its effects.
- **Conversation forest.** The root (#1), the standing agent `@ultimate` (#2),
  coordinator branches, and subagents. Messaging is `note`, `notify`
  (wake or note when a conversation finishes), `conclude` and `resume`,
  plus a tally line on the root.
- **Project memory.** At most 150 slugged entries (decision, fact, lesson
  or archive). Writes are all-or-nothing batches, and only `@ultimate` writes.
- **Tools.** `read`, `write`, `edit`, `bash`, `codemode`, `workspace`,
  `branch`, `subagent`, `remember`, `memory`, `note`, `notify`, `conclude`,
  `resume` and `restart`.
  - `edit` makes exact, unique, non-overlapping replacements, matched
    against the original text.
  - `bash` keeps the last 50 KB of output and saves the full output to a file.
  - `codemode` evaluates Agel in a sandbox that holds the journal and query
    helpers.
- **Isolated branches and the lander.** A branch can get its own git
  worktree. Settings `isolates.worktree.setup` lists shell commands run in
  a new worktree (with `ULTIMATE_SOURCE` naming the project) before its
  first tool call; a failure is reported to the branch, and its next tool
  call retries. Submissions queue for the lander, which handles them one at
  a time:
  1. merge the target branch in and run the worktree setup again;
  2. run the configured checks, rerunning them once to tell a flaky check
     from a broken one. A check is a command or `{"command", "timeout"}`
     (seconds, default 600); an array of checks is a group that runs at
     once ("a & b");
  3. fast-forward the target, retrying up to three times, and with
     settings `lander.push` push it to that remote (never forced; a failed
     push is reported, the landing stands);
  4. report to the conversation that started the branch, which wakes.
- **Layers.** Agents, skills and `settings.json` come from three layers:
  the clone, the user directory, then the project's `.ultimate/`. The
  project layer is read only when `--trust` is given. A later agent of the
  same name replaces an earlier one, unless it only has `addTools`; then it
  overlays (adds tools, appends its instructions). Agel files in a
  non-builtin layer's `extensions/` load at boot, each form in its own
  handler, so a broken file is listed on the Extensions panel and in
  `(debug "extensions")` and the rest still load. The Agel repository has
  its own `.ultimate/` (families, worktree setup, lander checks, reviewer
  agents) as an example.
- **Review team.** The `reviewer` agent runs the original's flow: it
  starts every `reviewer-*` definition at once with one
  `(subagent ("reviewer-a" "reviewer-b") task)` call (a list of agents runs
  them in parallel and answers when all have), then an
  `adversarial-reviewer` pass, and merges the verdicts.
- **Providers.** `claude-code` drives Claude Code the way the original's
  provider (Pi's `pi-claude-code`) does: Claude Code's own tools, settings,
  slash commands and the user's MCP servers are off, and Ultimate's tools
  are native tools. They reach Claude Code as an "sdk" MCP server, the
  Agent SDK's in-process kind: Claude Code sends `initialize`,
  `tools/list` and each `tools/call` to Ultimate as control requests on
  its stdout, and Ultimate answers on its stdin (`--input-format
  stream-json`). So each conversation's agent loop runs in one warm
  `claude` process. Claude answers with `tool_use` blocks; a step ends when
  the message stops for tool use and the first call has come in; Ultimate
  runs the calls as usual and answers them by Claude's own tool-use id,
  which the call carries. Claude Code sends parallel calls one at a time,
  so the later calls of a message are answered from the journal as they
  arrive. A finished turn leaves the process waiting for the next message;
  it is closed after an idle hour or when its conversation concludes. The
  process keeps a Claude Code session (`--session-id`, then `--resume`
  after a restart, a core swap or a host swap), so a new process
  continues from the one-hour prompt cache. A new session starts when the
  system prompt, the model, the folder or a compaction changed. Session ids
  are kept in `<home>/claude-sessions.json`. In a live Haiku run on each
  seed, a message with three parallel calls took one process and 5 to 6
  seconds. A second run on the same home resumed the session: it read 7.2k
  tokens from the cache and wrote about 100. Replies keep a fenced `call`
  block of the same calls, so the journal and other providers read them as
  before. `"claudeNativeTools": false` goes back to call blocks: Agel forms
  in the reply, one `claude -p` per turn on the same session, and Claude's
  `<invoke name=...>` markup read as calls. `openai` talks to an OpenAI-compatible endpoint over plain HTTP
  (llama.cpp, Ollama, LM Studio, vLLM; the host has no TLS). `anthropic`
  calls the Claude API through `curl` with the `ANTHROPIC_API_KEY` secret
  or an `ant auth login` profile, with the system prompt and transcript as
  cache breakpoints. Each conversation can run its own model and effort.
  `scripted`
  replays a file of replies for tests. Its position is counted from the
  journal, so a restarted process continues the script. Token use and
  cost are kept per conversation (a `usage` record per model call).
- **Work in flight.** A model call, a shell command, a subagent or a
  question to the user is an operation the loop starts and polls; up to
  `concurrency` (6 by default in `web`) run at once, across conversations.
- **Web UI** (`web.agel`, `server.agel`, `web/ui.css`, `web/ui.js`). The
  server renders HTML in Agel and pushes changed regions over one event
  stream; `ui.js` (9 KB, no build step) applies them and posts actions.
  See [Web UI](#web-ui) for what it covers.
- **Core swap with rollback** (`supervisor.agel`):
  1. An agent edits Ultimate's own source and calls `(restart)`. The core
     exits with 75.
  2. The supervisor runs `self-test` on the candidate core.
  3. If the self-test passes, the supervisor keeps a copy of the candidate
     as the known-good core and backs up the journal (the newest two backups
     are kept).
  4. If it fails, the supervisor restores the known-good copy over the source.
  5. The core restarts and replays the journal. The conversation that asked
     is told "Build changed" or "Build rolled back".
  6. A core that crashes is restarted with backoff, up to three times.
- **Live redefinition** (`extensions/reload.agel`, the `reload` tool): for
  a change to functions and tools only, `(reload)` runs the same self-test
  on the candidate and then evaluates the changed definitions in the running
  world with the seeds' reflective `eval`: no exit, no replay. Changes to
  state, hooks, top-level calls or the manifest are refused and go through
  `(restart)`. See [self-change.md](self-change.md#live-redefinition).
  Live, on Claude Sonnet through Claude Code, both seeds' @ultimate took
  "change your own to-do tool so an empty list reads (nothing to do), apply
  it without restarting": each edited `ext.agel` in its clone, called
  `(reload)` and showed `(todo list)` answering `(nothing to do)`, with no
  swap. The Nim run took 12 s. The Rust run took 632 s: @ultimate first
  delegated to branches, and only @ultimate holds `reload`. `(reflect
  "name")` names the clone's directory, since its paths are relative and an
  agent's `bash` runs in the project.
- **Host swap with rollback** (`supervisor.agel`, the `rebuild-host` tool):
  the same loop one level down, for the Agel host the core runs on.
  1. An agent edits the host (`crates/agel-core` and `crates/agel-host` for
     the Rust seed, `seeds/nim/agel.nim` for the Nim seed, `conformance/`
     for both) and calls `(rebuild-host)`, or `/rebuild-host` at the prompt.
  2. The supervisor builds a candidate into `<home>/hosts/<n>`: `cargo
     build -p agel-host` or `nim c` on the source next to the clone
     (`--host-source` or `ULTIMATE_HOST_SOURCE` to point elsewhere). Which
     seed is the one it was started on.
  3. The candidate must pass the shared conformance corpus (`cargo test -p
     agel-core --test conformance`, or the candidate's own `agel conform`),
     then the rest of the language gate (below) on the same tree, then
     Ultimate's `self-test` running on the candidate.
  4. Passing, it becomes the host every later core runs on
     (`<home>/host-good`, kept across restarts); the conversation hears
     "Host changed". Failing, the core restarts on the current host and the
     conversation gets the stage that failed and its output (the compiler's
     error, the corpus lines that differ), so the agent can fix it.
  5. If the core keeps crashing on a rebuilt host, the supervisor goes back
     to the host before it.

  So `ultimate/ultimate-supervised web --project .` in this repository is
  UltimateAgel developing itself and the language under it, on either
  seed. The supervisor process stays on the host it was started with; the
  corpus is part of the source, so a deliberate change to the language is
  a change to the corpus and to both seeds.
- **Reflection and the language gate** (`extensions/reflect.agel`; how
  Lisp and Smalltalk did this, and what is still missing, in
  [self-change.md](self-change.md)): every
  layer under the core can be read and changed from inside a running
  Ultimate, and each change has a check.
  - `(reflect)` describes the running Ultimate: which seed and host
    generation it runs on, the core's files and journal, the source tree,
    and for each layer (the core, this seed, the other seed, Agel in Agel
    in `crates/agel-stdlib/stdlib.agel`, the bootstrap in `bootstrap/` and
    `conformance/core`) where its source is and what checks a change to
    it. `(reflect "name")` gives a name's definition in the running core
    (file, line, source), where each seed's host table and evaluator and
    the standard library define it, and the core lines that use it
    (Smalltalk's implementors and senders). `(reflect "changes")` lists
    the swaps and rollbacks the supervisor logged in `<home>/changes.agel`.
  - `(check-language)` runs the language gate on the source tree without
    swapping: both seeds on `conformance/core` (so a change to one seed's
    semantics fails until the other seed and the corpus agree), the
    metacircular corpus (Agel evaluating Agel), and the Common Lisp
    reference against the Rust seed. A check whose tool is missing is
    named as skipped, never counted as passed. On this repository it takes
    about 16 s from either seed. `(rebuild-host)` runs the same gate before
    it swaps.

### Not ported

- TLS in the hosts: HTTPS goes through `curl` as a child process.
- What the [parity audit](ultimate-parity-audit.md) lists as partial or not done.

The port also has modes the original lacks: `serve` (a terminal prompt,
one input at a time) and `run` (one input, headless); the original is the
web app and its dashboard.

## Web UI

`ultimate/ultimate web` starts the server on the first free port from 4747
(or `--port`, `ULTIMATE_PORT`, settings `port`), prints
`Ultimate: http://127.0.0.1:PORT` and opens a Chrome app window on
`ultimate.localhost` unless `--no-open`, as the original does. It admits
only loopback Host and Origin headers.

One `io/wait` loop serves the browser, the models and the tools. Each page
is an event stream; the server keeps what it last sent for each region
(top bar, sidebar, conversation header, transcript blocks, live status,
composer, panel, status bar, dialog) and sends a region again only when
its HTML changed. A transcript block is cached by its last entry, so a
long conversation is not re-rendered when one entry is added, and an open
question card is not replaced while the user fills it in.

Extensions are Agel files under `ultimate/extensions/`, listed in the
manifest. Each registers what it adds through `extend.agel`: tools (and
which agents get them), journal records, panels, surfaces, dialogs, palette
commands, keys, status items, composer and message buttons, routes,
actions, prompt text, hooks (`boot`, `tick`, `input`, `turn-end`,
`commit`, `conv`), providers, a step before a model turn, fenced-block
renderers, and browser code. The Extensions panel turns any of them off
live; their UI, prompt text and hooks drop out, their records stay.

The [parity audit](ultimate-parity-audit.md) is the current ledger, item by
item, against the original at `c6c568f` and at `a67c6034` (v2026.12.2). Of
its 106 gaps 85 are closed, 6 partial and 15 moot; of the 73 changes since, 51
are closed, 16 partial and 4 not done. New since the table below was written:
threads, the Diff tab, the Settings page, the launcher and projects rail,
goals for every conversation, one Inbox with to-dos and failures, images as
image blocks on every provider, `watch_video`, ShowMe's tester agent, release
channels, one `message` tool, the landing lock and draining restarts.
**Programs** ([`extensions/programs.agel`](../ultimate/extensions/programs.agel))
is the port's own: a small application grown on request, checked before it is
live, undoable, and unable to reach files, the network or the system
([how](agel-os.md#how-it-changes-itself)).

The table: the TypeScript Ultimate at `c6c568f`, its 76 extensions by name
(done: does what the original's README says; partial: the note says what
is left; missing: not ported):

| Extension | State | Here | Notes |
|---|---|---|---|
| agent, sidebar, theme, notices, status-line | partial | `web.agel`, `icons.agel`, `web/ref.css` | The original's compiled stylesheet (`web/ref.css`, MIT, with its Inter font inlined) and its markup and utility classes, so each region looks as it does there, dark and light; its lucide icons in `icons.agel` |
| inbox | partial | `web.agel`, `extend.agel` (`definbox`) | Two panes as the original's: the list ("Waiting on you · N", oldest first; each row's agent, branch, kind tag, wait, amber past an hour, title and gist) and the selected item (the asking message with its lead as the title, Open in branch, the card or the item's own pane); j/k move the selection, ⇧↵ sends the picks, ⇧O opens the branch; "Nothing waits on you" with Back to @ultimate at zero. Items are the open questions merged with what extensions provide through `definbox` (the original's `InboxItems` point): the dream extension's "Start dreaming now?" ask with its buttons, as in the original. The sidebar, the surface tab and the status line count them all |
| system, activity | partial | `web.agel` | Full width without the sidebar, as the original's. Tabs Agents, Shortcuts, UI changes and Instance. Agents: an agent timeline over 30 min, 2 h or 24 h with the original's axis and lanes (runs are the spans between a conversation's `ready` records) and the event log with the original's source chips: all, events, tools, model, actions (what the user did: answers, choices, UI changes, queued input, to-dos, side chats), services (limits readings, cloud backups, ACP sessions, classifier pauses, showme verification) and reactors (automations firing, dreams, compaction, summaries, model fallbacks, goal decisions, drafted answers), errors only and a text filter, read from the last 256 KiB of the journal |
| conversations, lineage, messages, entries | partial | `forest.agel`, `store.agel`, `extensions/summaries.agel` | A summary model writes each branch's title, summary and feature when it starts, when it is steered and when it hands work to a subagent, and an activity line after each final reply, with the original's prompts and limits (80, 420, 32 characters and three words, 160); the sidebar shows the feature, the title, the activity and the summary on hover. The model is `summaryModel` in settings (`off` turns it off), else Claude Haiku through Claude Code, else the conversation's model. The calls run one at a time through a hidden conversation, so each is in the journal. A reply also refreshes the branch's tree-tally abstract (Ask, Diverged, State, Areas, Open) from its original intent and the previous abstract; the Memory surface and `/tally` show it |
| subagents, workspaces, codemode, coding-tools, prompt, self | partial | core | Commits made through `bash` carry `Ultimate-Conversation:` (`extensions/commit-trailer.agel`) |
| questions, todos, plan, side-chat, automations, onboarding | partial | `ext.agel`, `extensions/talk.agel`, `agents/side-question.md` | The original's question kinds: choice, multi (square checkboxes, several answers), confirm (Yes/No side by side, y/n keys), scale (numbered steps with end labels, at most 10) and text (with a placeholder); options with a detail line, a recommended pick ("my pick", chosen when the card opens) and a Markdown preview beside the options that follows the hovered or chosen one; the tool refuses repeated labels or questions and an option named "Something else"/"Other" (the card adds it). Letter keys choose on the first unanswered question. The answer reads as the original's (`1a. Topic: option`, `2a,b. Topic: a, b`, `3: text`, then `Note: …`). **Talk it through** on a card, as the original's side-chat question flow: a side chat forked from the agent that asked (its recent transcript, the asking message and the card with keys and "(your pick)" in the first message), on a read-only agent (`read`, `memory`, `search`, `fetch`, `draft_answers`); `draft_answers` fills the card's picks and note as a draft the user still sends, and refuses once the question is answered. The Inbox shows the chat under the card with its own input; on the agent surface it opens in the Side chat panel |
| review | partial | `web.agel` | Full width with its own file list, as the original's. A picker between uncommitted changes and each branch with a workspace, total and per-file +/− counts, split or unified layout (kept as a choice), A/D/M/R status letters and directory groups in the file list. Each file is drawn in the markup of the original's diff component (@pierre/diffs 1.5.2, with its stylesheet, `web/diffs.css`, Apache-2.0) inside a shadow root: the header with change icon and counts, bars, word-level changes inside paired lines (diffWordsWithSpace-style tokens), "N unmodified lines" separators, buffers where one side has no line, the original's theme overrides. `diffs.agel` writes that markup in Agel. Click or drag line numbers (or the "+" on hover) to open the inline composer ("What should change here?", Enter comments, Esc cancels); pending drafts sit under their lines with Edit and Delete; the footer has the count, "+ note", Discard and Send review (N) to the recipient picked in the header, and the sent text is the original's (`Review of ‹spec› (N comments)`, the note, each comment's place, side, fenced excerpt and text). Untracked files count as uncommitted changes; a file over 400 KB of patch, or past 8 MB in all, is listed as "Too large to show here" and binary files as "Binary file", with the original's caps; files off screen are skipped by the browser (`content-visibility: auto`), and a file over 300 rows is windowed as the original's virtualizer does: the grid arrives in a template, only the rows near the viewport (plus any with a comment open) are in the page with spacers for the rest, rows past the first 300 arrive plain and get their colours from `/api/review-lines` as they scroll in, and a redraw keeps the scroll position; a 3000-line file renders in under a second. Syntax colours come from a tokenizer in Agel with per-language rules (variables, properties, CSS units, shell commands and redirects, JSON keys, block comments and docstrings across lines) and the vitesse themes' colours; on eight sample files (Python, JavaScript, TypeScript, Rust, Go, shell, CSS, JSON) it gives 100% of characters the colour Shiki gives them in the original, in each of the eight sample languages; Rust format placeholders, Go printf verbs, Python f-string fields and JavaScript escapes inside strings are coloured as Shiki colours them |
| dream | partial | `extensions/dream.agel`, `chapters.agel`, `skills/dream` | The original's flow: the two dream automations open "Start dreaming now?" on @ultimate (Start, In 2 hours, Tomorrow 9:00, Skip) and ask it to park a handoff (`dream "park"`), and hold themselves while an ask, a dream or a prepared chapter is pending; Start (or ⌘K Dream…) wakes @ultimate with `[dream.requested]` and the next branch it starts is the dream; once that is concluded, "The dream is done" offers Fall asleep…, @ultimate prepares the next chapter (`dream "prepare"`: name, three learned lines, a handover of at most 12 000 characters, with the open conversations it does not name), and Fall asleep (refused while anything works) builds the seed (memory, open to-dos, open questions, choices, the ids to continue from), takes a final cloud backup when cloud is on (skipped with its reason otherwise), and switches. **Chapters**: one journal per chapter (`<home>/journal.agel` is the first, later ones in `<home>/chapters/<name>/`, listed in `chapters.json`), a switch is `pending-chapter.json` and a restart through the supervisor, the new chapter applies its seed once (conversation and entry ids continue), wakes @ultimate with `[dream.chapter]`, starts its first backup, and shows a morning card with Back to the previous chapter; ⌘K Chapters… lists them with Switch, the status line names a later chapter, and `dream "read"` / `dream "continue"` reach a conversation of another chapter (continued as a branch with a recap). `dream "stats"` and ⌘K Tool stats… report each tool's calls, failures and mean time over the last 7 days, the 20 most frequent errors with their newest conversations, and the tools never called, as the original's `stats` action does. Difference: the original re-creates automations and scripts from the seed; this port's automations are settings, so they carry over by themselves |
| models | partial | `extensions/models.agel`, `extensions/families.agel` | Model and effort per conversation (`⌘M`); subconversations inherit. Model families as the original's: default ("Ultimate"), review, fast, tiny, design and chat built in, more added in the Families dialog (model, thinking, color, remove; the agents and features on each, and pinned definitions); agent definitions name one (`family:`), a `model` pin wins; summaries run on tiny and previews on fast unless assigned elsewhere or pinned (`summaryModel`, `instance.model`); layers from the user's settings, `model-families.json` (this project's entry, the first save also `recent`) and the project's settings; a family whose provider has no login runs the same model id on one that has, else the default family; the model dialog picks a family and the chip names it. A conversation whose model's provider has no login switches when its next input is placed: the same id on a provider with a login (a subscription only to a subscription), else its definition's pin, else the instance's model; with none it keeps the model and says so once (a `model-fallback` record and a system entry). A reply on another model or thinking level than the one before gets a divider (`ran` records only the changes). The catalogue refresh from pi.dev is under Pi's API-key providers |
| claude-code | partial | `model.agel`, `claude-native.agel` | The Claude subscription, as the original's provider drives Claude Code: native tools through an "sdk" MCP server answered over the control protocol, one warm process per conversation, its Claude Code session resumed after restarts and swaps; streams, rate-limit readings for `limits`; its own tools and the user's MCP servers off. Models from every logged-in provider share one picker (`provider/model`) |
| (Pi's Anthropic provider) | done | `extensions/anthropic.agel` | Claude API through curl, cache breakpoints, cost from usage |
| compaction (Pi Durable) | done | `extensions/compaction.agel` | Model-written summary past `transcriptBytes`; the journal keeps every entry |
| goal | partial | `extensions/goal.agel` | `decide`, `goal-done`; `ask` answers itself while on a goal |
| pause | partial | `extensions/pause.agel` | Work in flight finishes; nothing new starts. A model call that fails with a rate limit (a 429, "rate limit", "too many requests") pauses Ultimate instead of ending the run: the run waits, a card in @ultimate names the provider, model and error with "Open rate-limited run" and Play, the chip reads "Rate limited · provider", and the popover says when it plays by itself. "Play by itself after N min" (default 30, or off) plays once per limit and notes it in each held run; a Pause you press waits for you. On Play the held runs retry their call (a model switched meanwhile applies) and each gets a note of how long it waited. `defmodelfailure` and `defrole` in the extension API make this possible |
| sounds | partial | `extensions/sounds.agel` | Synthesised in the page |
| read-aloud, dictation, screen-recorder | partial | `extensions/*.agel` | The browser's speech, speech recognition and MediaRecorder |
| attachments, share | partial | `extensions/*.agel` | Files saved in `.ultimate/attachments`; installable app and share target. Images reach the model as a file path, not as image input |
| context, info, tasks, status, setup, health, debug, presence, manager, shortcuts, secrets | partial | `extensions/*.agel` | |
| mcp | partial | `extensions/mcp.agel` | stdio servers (through a `tail -f` pipe) and HTTP servers; one `mcp` tool |
| tester, watchdog, recall | partial | `extensions/*.agel` | Recall matches words of the message against memory slugs and titles |
| parallel | partial | `extensions/web-tools.agel` | `search` (Parallel API) and `fetch` (no key) |
| video | partial | `extensions/video.agel` | Gemini through curl, YouTube URL or a local file |
| instance, update, projects, tailscale | partial | `extensions/*.agel` | `instance` tool (start, stop, list, logs; at most three) records the conversation that owns each preview and passes on the user directory, so a preview runs the same extensions |
| keep-warm, fast | partial | `extensions/*.agel` | Keep-warm, on by default as in the original: a ping 55 minutes after a conversation's last cache request resumes its Claude Code session without keeping anything (`--resume <id> --no-session-persistence`), with the same argv and the same tools (it answers `tools/list` like the conversation's process), so the cached prefix is the same, the cache renews and the transcript is untouched; it also works while the conversation's process waits on a long tool call; its usage counts. Every waiting conversation is kept warm, not only @ultimate, while your last input is under 8 hours old or any agent is working (a branch, a build, a host rebuild); never a concluded one or one whose model request runs; a failed ping waits for the next real answer. The `warm` chip and its popover show each session's state. On the anthropic provider, `max_tokens: 0` every four minutes |
| diagrams | partial | `extensions/diagrams.agel` | Flowcharts only |
| (Pi's subscription providers) | done | `extensions/subscriptions.agel` | The ChatGPT subscription (Codex backend) and GitHub Copilot as providers, device-code logins from the Logins dialog and Get ready, credentials in Pi's `auth.json` (mode 600); a Codex CLI login is read, never refreshed or written; only Pi-file logins can be logged out. The Claude subscription goes through Claude Code (`claude auth login`) |
| (Pi's cloud providers) | done | `extensions/clouds.agel` | Amazon Bedrock (Converse; a Bedrock API key, AWS keys signed by curl's SigV4, or the AWS CLI's credential chain) and Google Vertex AI (streamed Gemini; an API key, or application default credentials with project and location), Pi's model catalogue and prices for both. Difference: Bedrock's answer arrives whole, where Pi streams ConverseStream's binary event stream |
| (Pi's API-key providers) | done | `extensions/providers.agel`, `catalog-data.agel` | 36 providers from pi-ai's catalogue (OpenAI, Gemini, Mistral, Groq, OpenRouter, xAI, DeepSeek, Together, Fireworks, Hugging Face, Vercel AI Gateway, MiniMax, Moonshot, Z.AI, Azure, Cloudflare Workers AI and AI Gateway and the rest; 1347 models with prices), each over the API Pi uses for it (chat completions, Anthropic messages, OpenAI responses, Gemini), streamed. Keys under Pi's environment names or saved from the Logins dialog into Pi's `auth.json`; the picker lists a provider's models once it has a key. Azure takes its endpoint (`AZURE_OPENAI_BASE_URL` or `AZURE_OPENAI_RESOURCE_NAME`, normalised as Pi does), sends `api-key` and maps models to deployments (`AZURE_OPENAI_DEPLOYMENT_NAME_MAP`); Cloudflare's account and gateway ids fill their URLs. Those come from Secrets, the environment or the `env` of Pi's saved credential, and the Logins dialog asks for them. As `pi update --models` and the original's refresh, every provider's catalogue is fetched from pi.dev in the background at most every four hours (or from Models: Refresh model catalogue) and laid over the shipped one; providers are parsed a few at a time so the server keeps answering, and the result is kept as Agel data. `scripts/pi-catalog.py` regenerates the shipped catalogue from an installed pi-ai. Difference: Pi's `openai` is `openai-api` here, since `openai` is the local endpoint |
| limits | done | `extensions/limits.agel` | Claude's 5-hour and 7-day windows from Claude Code's `rate_limit_event`, ChatGPT's from `wham/usage`; a status chip and a dialog with bars; a provider's usage-limit error marks its window full |
| classify | partial | `extensions/classify.agel` | `classify` in codemode through TypeSafe (`TYPESAFE_API_KEY`, model `jev-1.14.0`); a 401/402/403 pauses calls for 15 minutes. Off by default, as in the original |
| phase | done | `extensions/phase.agel` | Asks Jev the original's question about the running work and keeps answers at confidence ≥ 0.6; without TypeSafe, read from the running tool |
| sender | done | `extensions/sender.agel` | `[Sender: name <login> · device · local time]` before each typed, queued or answered message, from Tailscale's identity headers, the user agent and the browser's time zone |
| viewers | done | `extensions/viewers.agel` | Each person's last place (conversation, surface, panel) by Tailscale login; a new page opens there |
| documents | done | `extensions/documents.agel` | The conversation's extension documents in the right panel, through a renderer when one is registered, else as a tree |
| ui | done | `extensions/ui-log.agel` | The UI change log on the System surface: setting, before, after, who (person and device, or an agent) |
| acp, antigravity | partial | `extensions/acp.agel` | Model `acp/antigravity` (or any agent in settings `acpAgents`): one agent process per conversation over JSON-RPC on stdio, the session id in the journal and loaded after a restart, only the new message sent, Ultimate's tools over an MCP endpoint on this instance (not the agent's own read/write/bash…), permission cards with the agent's options, Stop as `session/cancel`, `fs/read_text_file` and `fs/write_text_file`; the `antigravity` tool delegates in a nested conversation with `--dangerously-skip-permissions`. No composer controls for the agent's own modes and models |
| page-agent | done | `extensions/page-agent.agel` | `ui snapshot / query / act` runs on the user's page that shows the calling conversation (else any open page) through its event stream and answers by POST; 15-second limit that says whether the page took the request. Off by default; the original's ui-sdk facets are plain DOM controls here |
| browser, reel | partial | `extensions/browser.agel`, `extensions/reel.agel`, `web/reel.js` | `screenshot`, and `browser` steps (click, fill, press, wait, eval, until, viewport, final screenshot) on one shared headless Chrome over `--remote-debugging-pipe` (perl turns its NUL-ended messages into lines both ways); every step waits up to 30 s. No `send`/`ui` steps (page-agent drives Ultimate's own controls). The reel: a chip on question cards, the branch's reel on landing cards and a full-screen player, as the original's |
| push | partial | `extensions/push.agel` | Web Push with no payload: a VAPID JWT signed ES256 with openssl (the DER signature turned into r‖s by perl), the service worker fetches the text from `/api/push-latest`; questions, @ultimate's answers and failures, `push!` for other extensions; nothing while a page reported itself on screen in the last 15 s; 404/410 drop the subscription. No inline Reply/Approve buttons. Off by default |
| cloud | done | `extensions/cloud.agel`, `extensions/backup.agel` | The original's Worker protocol (`PUT/GET /sync/snapshots`, `POST /sync/backups` with the parent rule and its 409s, `GET /sync/register`) through curl: Back up now, Back up anyway, the `backup` tool, Join (token checked against the register first), satellite and local-only states, the status chip and popover, and `ultimate restore [name\|key] [--snapshot id] [--dry-run] [--yes]` with the `ultimate/*` branches (fast-forward or kept as `ultimate-moved/`). Snapshots are in the original's format: zstd parts in chunks of at most 16 MiB, each sealed with AES-256-GCM under the key HKDF-SHA256 derives for the snapshot, the AAD naming snapshot, part, index and last, so altered, swapped, reordered or foreign chunks fail (`openssl` does the AES, GHASH is in `extensions/cloud-gcm.pl`, core perl). Backups are per chapter as in the original: a later chapter backs up as `<key>@<name>` with its record in its own folder, and `restore` defaults to the active chapter (`--chapter <name>` or an explicit `<key>@<name>` picks another, installed into that chapter's folder and made active). `bench/ultimate-cloud.sh` backs up and restores against the original's own stand-in for the Worker (`extensions/cloud/test/cloud-stub.ts`). The snapshot's database is the original's (`extensions/durable.agel`), and the port's journal rides along as an extra `journal` part the original ignores, so the original's own restore (`scripts/restore.ts`) takes a port's backup and the port's restore takes the original's (importing its database). Backups in the port's earlier format (base64, AES-CTR and HMAC) still restore; `restore --sqlite <file>` writes only the database. `backup.agel` keeps the simpler daily backup to a folder or upload URL |
| durable | done | `extensions/durable.agel`, `durable-schema.sql` | `ultimate export-durable <file>` writes the home's conversations as the original's pi-durable SQLite database: its own DDL (`durable-schema.sql`, taken from its database), one id sequence over conversations, documents and entries, conversations with their owners, `pi.agent` (cwd, model), `ultimate.metadata`, `ultimate.agent-profile`, the root's `ultimate.standing-agents` and each parent's `ultimate.subagents`; user turns as `pi.user` (the sender line in `data`), assistant turns as `pi.assistant` with a `toolCall` per call, tool results as `pi.tool-result`, notes as `board.message`, reports and notices as `lineage.note`. `ultimate import-durable <file>` is the reverse, into an empty home (a restore of the original's backup runs it): the root and @ultimate onto #1 and #2, other conversations with turns as subagents, the entries with their times. `bench/ultimate-durable.sh` (in `tests/all.sh` on both hosts) checks the export with `sqlite3` and imports it back; with `REF` set the TypeScript Ultimate opens it as its own database and continues @ultimate, and its request to the model must carry Agel's turns and tool results. Not exported: tasks and submissions (runs in flight), the original's per-extension documents the port has no state for (they start empty, as in a fresh original), and a model for conversations on the provider's default (the original then uses its own default) |
| splash | not needed | | The server answers 70 ms after start |
| showme | done | `extensions/showme.agel`, `web/showme.js`, `web/showme-runner.js`, `agents/showme*.md` | When a branch with a running preview (the `instance` tool) asks a question: a `showme-brief` conversation rewrites the intent and question, a `showme` conversation with only `browser` and `showme_save` records a route by visible labels, and only a replay on `/?showme=<c>:<call>&verify=<token>` (the same player and in-preview runner a person gets) makes it ready. The card row (preparing, `Show me · N steps`, route changed, preview stopped, or reported), the walkthrough tab (1440 px stage scaled to fit, gliding cursor, ring and dimming, spoken lines, Back, Pause, Forward, Stop, Play, a one-use play grant), popups closed only when marked `data-showme-dismiss`, problems to the branch as notes, and repair of a broken step. The player keeps the original's pacing: a 300 to 700 ms glide at 0.6 ms a pixel, 350 ms on the target before acting, 1.2 s plus 50 ms a character to read a step, and the same waits (30 s for a target, 10 s for a step's expected state, 30 s for the preview, 60 s for an answer). The recorder explores with the `browser` tool's `snapshot` and `act` steps, which share the runner's matcher |

### Side by side with the TypeScript Ultimate

Both UIs were run on the same project (one Python file, Claude Haiku
through Claude Code) and compared surface by surface. Fixed in this round:

- message times are local (the browser's zone, else `date +%z`), not UTC;
- the onboarding prompt and the dream prompts show as a labelled divider
  with the text folded, not as a raw user message; the onboarding prompt
  names the project, its path, the model with its context window and
  whether it is a git repository, and the `how-ultimate-works` skill is
  the original's five-beat walkthrough;
- the status line's context window comes from the model catalogue (1.0M
  for Claude Haiku 5.5, not a fixed 200k), cost is priced per step from
  the catalogue and rounded, and the footer shows tokens in and out;
- Pause is always in the footer;
- an answered card drops the sender line; a sent answer can be undone for
  3 s (Esc undoes, Enter sends at once);
- Memory has the original's subtitle, empty text and Dream button;
- Review, System and Inbox as in the table above.

A second round made the port look like the original rather than like it.
The page loads the original's compiled stylesheet (`web/ref.css`, served
before `web/ui.css`, whose rules sit in a lower cascade layer so the
utility classes win) and the regions are written with the original's
markup and classes, taken from its rendered DOM: the title bar and surface
tabs, the sidebar (project block with its colour swatch, @ultimate's mark
with its presence dot, Inbox row with the oldest wait, the Lander,
In flight, Active automations, Landed and Concluded sections), the
conversation header, the pinned prompt bar, message cards with hover
actions, the question card (lettered options, a check on the chosen one,
"my pick", the note box, the key hints, Talk it through, Dismiss, Send),
the composer (Normal / Side chat, the model chip with its family dot, the
attach, record and dictate buttons, the send arrow), the status line
(token rate, agents, spend, Pause, automations, update, warm, the limit
bar, live and generation), the two-pane Inbox, System, Review and Memory.
A third round closed the remaining behaviour gaps on those surfaces:
Inbox items from extensions (the dream ask), Talk it through as a forked
read-only side chat that drafts the card, the System sources actions,
services and reactors, and popovers for the status-line and model chips
(the pause popover shows "Pausing… N tasks running" and "Paused · safe"
with Play, as the original's status line does). Those popovers now carry
the original's contents too: the usage limits per provider with their
marks, bars, "resets Thu 17:38 · in 1d 1h" and stale or error states; the
keep-warm list with its "Keep @ultimate warm" switch (the chip stays while
the extension is off); and the model picker's family rows, effort levels
and "Other model…", with Shift+Tab cycling effort.

A fourth side-by-side pass on one build found three more differences, now
fixed. The status line keeps the original's slot order (lower `order`
first: dream, Pause, automations and update, warm and limits, then live).
The right-hand panel sits beside the conversation only; Inbox, System,
Review and Memory use the full width, as in the original. And the Reel is
no longer a top-level gallery of the newest screenshots: as in the
original, a **Watch the reel** chip (three thumbnails, "N screenshots",
"+N earlier" past 40) sits in every question card with at least two
frames, in the conversation and in the Inbox's reading pane. Its frames
are the `screenshot` and `browser` results of the branch and every
conversation under it, since the branch's previous question; identical
images in a row are one frame marked ×N, and each frame is labelled with
its agent and step (URL, width, the last click or fill). The player is
full screen: it autoplays at 1.6 s a frame with a 300 ms crossfade, the
left and right thirds (or ←/→, or a swipe) step, the middle (or Space)
pauses, a filmstrip jumps, the speed (1×, 2×, 0.5×) is remembered, and the
question's card shows under the last frame. Each landing card carries the
original's "Watch the branch's reel" button, which loads the whole
branch's frames when pressed and says "No screenshots to replay" when
there are fewer than two.

Since that pass, the last differences are closed too:

- Review's syntax colours come from Agel rules, not Shiki's grammars, and
  now match the original on every character of the eight samples above
  (23 697 of 23 697). That includes where Shiki's grammar is plainly wrong:
  TypeScript type arguments opened at a line's end (`actionRef<`) lose
  their type scope until a line starts with `>`, so keys read as functions
  and types as variables there, and the port copies that reading (a "ts<"
  state carried from line to line, like an open comment). The rest were
  shell (case patterns, `export` lines, `$((…))`, a quoted command name),
  Rust (`const` names, `use` lines, `<&`, `Vec::new()`), Go (`chan T`),
  JavaScript (`?.`, a key or member assigned an arrow function) and CSS
  (`:root`, `[attr]`, `*`, negative numbers, animation keywords).
- The skills ship as the original's: `pi-harness` and `solid-ui` are its
  files unchanged (they apply when the agent works on a TypeScript
  Ultimate). The port also keeps its own `agel-harness`, `web-ui` and
  `dream`, and its `write-extension`, `verify-ui` and `ui-preview-round`
  describe the port's stack (the `extend.agel` API, the port's
  `screenshot`, `browser` and `instance` tools) in place of the original's
  TypeScript one, which this checkout does not have.
- The memory index line and body limits count characters as the original
  does (JavaScript's `.length`, so UTF-16 units), with its message.

Both seeds draw the same pages. The side-by-side pass against the
original ran on the Rust seed; for the Nim seed, two copies of the same
instance (project, journal, settings) were served at once, one per seed,
and every surface's HTML compared (`/`, Inbox, System, Review, Memory,
History and @ultimate's conversation: 114 KB, 45 KB, 170 KB, 865 KB,
32 KB, 57 KB). They are byte for byte the same apart from each copy's own
path, the moment each fetched the usage limits and a measured duration on
System, so the comparison with the original holds for both. Live updates
are the same region patches on both, which `web.sh` and `ext.sh` check
per seed.

One addition, not a difference: **confinement**. Pi Durable's `bash`
spawns the shell in the working directory with no sandbox, and the port
does the same by default. With settings `confineTools: true` (or
`ULTIMATE_CONFINE=1`), writes from `bash`, `write` and `edit` are kept to
the working directory, the project (so a branch's worktree can still
commit) and the temp directories: `bash` runs under `sandbox-exec` on macOS
and `bwrap` on Linux, and is refused when neither is installed; `write` and
`edit` refuse paths outside those roots or with `..`. Reads and the network
stay open, and caches outside the project (npm, pip) cannot be written.
`tests/confine.sh` checks it on both seeds on macOS; the `bwrap` path has
not been run.

## What is still missing

An audit of every extension README of the original against the port found
106 behaviours the port lacks or has only in reduced form (19 large); the
rows above marked "partial" are those extensions. The list, with the
README's words and where the port was searched, is in
[ultimate-parity-audit.md](ultimate-parity-audit.md). Until those are
done, the port does not completely match the original's functionality,
whatever the surfaces and colours above show.

## Tests

`sh ultimate/tests/all.sh` runs every test on one host. Set
`AGEL_HOST="seeds/nim/agel host"` to run them on Nim. Both hosts pass all
of them:

| Test | What it proves |
|---|---|
| `prelude-test.agel` (26 checks) | List, text and JSON helpers, including 100 000-element lists and UTF-8 escapes |
| `core-test.agel` (82 checks) | Layer overlay and trust, the settings deep merge, memory rules, edit rules, notes, notify, conclude and resume, replay equality, the transcript cache; question kinds, their validation, the card each draws, its form answers and the reply wording; popover helpers (durations, "ago", limit labels and levels, the warm switch) |
| `scenario.sh` | The end-to-end run described below, with a golden transcript |
| `recovery.sh` | `kill -9` in the middle of a tool call (the unsafe call answered "interrupted", the safe one rerun), then a torn journal tail |
| `swap.sh` | Under the supervisor: one swap that passes, then a broken prelude that is rolled back, with the conversation finishing on the restored core |
| `summaries.sh` | The scenario's branch on the scripted provider with a `summary` script: the model title, summary and feature at the start, the activity line after the final reply, the feature cut to three words, the abstract and `/tally` showing it, all through the hidden summary conversation; without a `summary` script nothing changes (`scenario.sh`) |
| `providers.sh` | Against the fake model service: Bedrock with an API key and with AWS keys and a session token (SigV4-signed by curl), Vertex with an API key; Groq (chat completions), MiniMax (Anthropic messages, key from Pi's `auth.json`), OpenAI (responses), Gemini, Azure (endpoint, `api-key`, deployment map), Cloudflare Workers AI (account in the URL) and AI Gateway (account and gateway from `auth.json`); usage and cost recorded, the services' own errors and the missing-key messages. `ext.sh` saves and removes a key from the Logins dialog |
| `families.sh` | Headless: with tiny on a scripted model, the scenario's scout (`family: tiny`) records its family and runs on tiny's model and thinking, summaries run on tiny, nothing lands in the UI change log. Web: the Families dialog adds a family, saves a model, thinking and color into `model-families.json` (project entry, first save as `recent`), moves a feature, removes the family (its features go back), refuses to remove a built-in; picking a family in the model dialog sets model and effort. On the Claude API against the fake service: a model without a login falls back to the instance's model on the next input, a subscription model with no replacement is kept and asked about once, and a reply on Haiku after the default gets a divider. A fake pi.dev adds a Groq model in the background: it is saved and offered, an image model is not, and providers it lacks keep the shipped list |
| `keep-warm.sh` | Against a stand-in Claude Code on PATH (its native side is Agel, `tests/keep-warm/fake-claude.agel`, run on the seed under test), twice. Native tools: one process for three turns; Ultimate answers its `initialize` and `tools/list` (bash with `command` required) and each `tools/call` with the right result; of a turn's two calls, the second is sent only after the first is answered and is answered from the journal; a reply split over two messages keeps its text. Then call blocks (`claudeNativeTools` false): the later turns resume the session. Both: the first turn starts a session (a UUID); during a slow shell step the ping falls due (`afterMs` 2 s), resumes the session without keeping it (in native mode with the same tools), its usage is counted and it is not in the journal |
| `reflect.sh` | @ultimate calls `(reflect)` (the overview names its seed, and the Rust checks as skipped on a tree without them) and `(reflect "reflect-overview")` (file, line, source); `(check-language)` passes; a Nim seed whose `*` starts from 2 is refused at "nim seed: conformance", whichever seed Ultimate runs on; put back, the gate passes again. Needs `nim` |
| `reload.sh` | Under the supervisor, @ultimate edits the to-do tool's empty text and calls `(reload)`: the candidate passes the self-test, the tool is redefined in the running world through `eval` with no swap, the next `(todo list)` answers with the new text, the known-good copy takes the file and `changes.agel` records it; a changed state variable (`*warm-checked*`) is refused with what needs `(restart)` |
| `confine.sh` | With `ULTIMATE_CONFINE=1`: `write`, `edit` and `bash` write in the working directory and `/tmp`; a write outside, a `..` path, an edit outside and a `bash` write outside are refused or blocked by the sandbox, while `bash` still reads outside. Skipped when neither `sandbox-exec` nor `bwrap` is installed |
| `host-swap.sh` | Under the supervisor, on a copy of the seed's source: @ultimate edits the host and calls `(rebuild-host)`; the rebuilt host passes the corpus and the self-test and the core's own process is then the new binary. A host whose `*` starts from 2 builds but is refused by the corpus, one that does not compile is refused at build, and the conversation finishes on generation 1. About 7 s on Rust, 5 s on Nim |
| `events-test.agel` (40 checks) | The event words on each host: processes, an open stdin written in order and past a pipe's buffer, sockets, `io/wait`, UTF-8 cuts and invalid bytes, 1 MB in and out, closing twice |
| `web.sh` | The web server over HTTP with curl as the browser: the page and assets, a foreign Host refused, the event stream, a message from the composer, a question card answered, the plan and to-do it leaves, timestamps in the journal; Review in the diff component's markup (shadow root, split, word change, file list, `/diffs.css`, an untracked file, a binary placeholder), a line comment through the composer to a pending draft and the footer, and the sent review in the original's text with the excerpt |
| `team.sh` | With a scripted model, user-layer settings and agents: a worktree setup that writes a file and sees `ULTIMATE_SOURCE`; a user extension's tool (and a broken extension listed as a load error); the reviewer starting `reviewer-a` and `reviewer-b` in one call with both answers back; the lander running a check and a group with a timeout ("passed: sh hello.sh & test -f setup-ran") and pushing the landed `main` to a bare remote |
| `pause.sh` | The rate-limit pause on a scripted provider that answers 429 once: with Play by itself off the run holds (card, chip, popover) and nothing retries until Play, then it answers with a note; with it at 1 minute (shortened by `ULTIMATE_PAUSE_MINUTE_MS`) the run plays by itself with a divider; a Pause you press never plays by itself |
| `names.sh` | No two manifest files define the same top-level name (Agel has one namespace), except deliberate wrappers |
| `ext.sh` | Every panel, dialog and surface renders; status, manifest, attachments, secrets (never in the journal, mode 600), shortcuts, the model picker, pause and play; a hands-off goal whose turns call an MCP server written in Agel, draw a diagram and start a background test; then the anthropic provider against an Agel Messages-API endpoint, with usage, cost and compaction; documents, the UI change log, a Tailscale user on a phone (sender line with time zone, their own place for new pages); then, against the same endpoint standing in for OpenAI, GitHub and TypeSafe (`HOME` and Pi's directory are temporary, no real login is touched): ChatGPT and Copilot device logins and turns, the ChatGPT usage limit, `classify` from codemode and the Jev phase, the `ui` tool, `browser` driving this instance's page in a real headless Chrome (skipped without Chrome), Web Push whose VAPID signature openssl verifies and a 410 that drops the subscription, and an ACP agent written in Agel: its turn, a permission card, Ultimate's tools over MCP, a file read, Stop |
| `cloud.sh` | In the original's format, against a local Worker (`bench/cloud-worker.py`: sealed objects are raw bytes, which Agel's sockets can't carry), and `restore --sqlite` writes the backup's database: two machines back up one project, the second is refused on a stale parent (409) and forces; an agent backs up through the `backup` tool; Join refuses a wrong token before storing anything; the restore refuses beside a live Ultimate, verifies a dry run, brings back the journal and a deleted `ultimate/*` branch, needs `--yes` to replace a home and keeps the old one aside; another snapshot key, a flipped byte and a chunk from another backup all fail the integrity check; a later chapter backs up as `<key>@two` with its record in its folder and restores into that folder; no secret reaches the log, the journal or a process's arguments |
| `bench/ultimate-durable.sh` | Two turns (one with a shell call) exported as the original's database: integrity check, schema version 3, user, assistant and tool-result entries, the result naming its call, one record id per row; imported back into an empty home with the same entries and the call, and the journal replays; with `REF` set, the TypeScript Ultimate continues the conversation from it |
| `dream.sh` | Under the supervisor with a scripted model: the dream automation fires, the ask opens and @ultimate parks its handoff, and the automation does not fire again while the ask is open; Start runs the dream branch; once it is concluded, Fall asleep… has @ultimate prepare the next chapter; Fall asleep restarts into it, where the seed is applied once (memory, to-dos, ids that do not reuse #3) and @ultimate reads the first chapter's dream; the status line names chapter 2; Back to restarts into the first chapter as it was left, and its sleep is recorded as asleep |
| `showme.sh` | With headless Chrome and a scripted model: a branch starts a preview and asks; the recorder never gets the branch's wording or file names; a route with a missing label fails its replay inside the preview, the second passes, the card offers `Show me · 2 steps`; a stale token is refused; a broken step from the player re-records the route and the card says it changed |
| `web-swap.sh` | The web server under the supervisor: `(restart)`, self-test, swap, back on the same port, the conversation continues |
| `run-then-web.sh` | A home a headless `run` made, opened in the browser UI: the server survives its first ticks (run-mode journals have no entry times, which the idle automations read) and the page shows the run's reply |
| `self-test` | What the supervisor runs on a candidate core |

The scenario runs this sequence:

1. `@ultimate` remembers a fact and starts an isolated branch.
2. The coordinator asks a scout subagent, edits a file, commits and submits.
3. The lander runs `check.sh` and lands the change on `main`.
4. `@ultimate` wakes and queries the journal with `codemode`.
5. A second process replays the journal and answers a follow-up.

`AGEL_HOST2` makes the second process run on the other host. Cross-host
replay passes in both directions. The two hosts write byte-identical
journals (54 records, 5054 bytes).

A live run with `--provider claude-code --model haiku` on each host
answered a question by calling `read` and then replying.

## Measurements

Machine: Apple-silicon Mac, macOS 26.2, internal SSD, release builds
(Rust `--release`, Nim `-d:release`). Data comes from `sh bench/ultimate.sh`
(scripted provider), `/usr/bin/time -l` and `bench/micro.agel`. Each number
is one run, except the comparison table below (medians of four).

### Against the TypeScript Ultimate

`REF=<clone> sh bench/ultimate-web.sh` starts each server fresh on an
empty project, one after another, all three talking to the same scripted
OpenAI-compatible endpoint written in Agel (`bench/model-endpoint.agel`).
The endpoint answers at once, so the turn times are the harnesses
themselves. The client (`bench/web-client.agel`, also Agel) sends a
message and waits for the answer: on UltimateAgel by polling
`/api/state` every 2 ms, on the TypeScript Ultimate by reading its event
stream (`answerAt`, `busy`). The reference is commit `c6c568f` on Node
26.14.0, with Pi's scripted-provider setup from its own e2e tests and
onboarding off. Four runs; 20 turns per kind in each.

| Median of 4 runs (range) | Agel, Rust host | Agel, Nim host | TypeScript Ultimate |
|---|---|---|---|
| Boot: spawn until `GET /` answers | 361 ms (316–393) | 299 ms (295–307) | 6 678 ms (6 447–6 744) |
| Memory footprint of the process tree, idle | 26.6 MiB (26.5–26.8) | 24.5 MiB (24.4–24.8) | 488 MiB (475–490) |
| … after the 40 turns | 21.7 MiB (21.5–21.8) | 19.5 MiB (19.4–19.5) | 487 MiB (474–489) |
| Resident memory (RSS), idle / after | 37.6 / 48.3 MiB | 35.2 / 44.6 MiB | 688 / 687 MiB |
| CPU time of the process tree, whole run | 2.3 s (2.3–2.4) | 2.2 s (2.2–2.2) | 7.6 s (7.5–7.7) |
| Turn with one reply: median / p90 | 83 / 105 ms | 86 / 103 ms | 111 / 123 ms |
| Turn with one shell call (two model calls): median / p90 | 140 / 147 ms | 144 / 155 ms | 189 / 210 ms |
| Request to the model, mean bytes per call (text turns) | 25.5 KB | 25.5 KB | 55.8 KB |
| Page: HTML / with its scripts, styles and icon | 121 / 478 KB | 121 / 478 KB | 3.9 / 1 486 KB |
| `GET /` latency, median of 30 | 2.5 ms | 2.4 ms | 3.1 ms |
| State directory after the run | 48 KB | 48 KB | 58 MB |

Measured on 2026-12-09 after the voice, sounds, side-chat, tester and
dream work (65 extensions). Against the previous set the model request
grew from 13.1 to 25.5 KB a call (the original's agent definitions for
@ultimate and the coordinator, ported in full, and the extensions' tool
descriptions) and the page from 40 to 121 KB of HTML and 344 to 478 KB
in all (the read-aloud player, the sound engine, dictation and the side
chat's window are in the page's script and markup rather than fetched
on demand). Turns are about 6 ms slower on the reply and 11 ms on the
shell call, boot about 30 ms; memory, CPU and `GET /` are unchanged.
The port still sends less than half the original's prompt per call.

Both sides run with every extension they ship loaded: 57 on Ultimate in
Agel, the reference's own set. Measured after the popovers took the
original's contents, long diffs were windowed and the five stack skills
shipped: the request grew from 11.1 to 13.1 KB, almost all of it the new
skills' descriptions in the system prompt (the original lists its skills
the same way), and the page by 6 KB of windowing and popover code; boot,
memory and turns are within the earlier runs' spread. A profile of the
page then found three costs paid on every render: the context header
built the whole system prompt to print its size (8 ms), whether an
extension is on was worked out afresh hundreds of times a page (28 µs
each, through every grant of every tool), and the token rate re-read the
journal's tail. Each is now kept until the journal moves or settings
reload (the token rate for a second), which brought `GET /` from 22 to
9 ms and the CPU of the whole run from 3.3 to 2.3 s. The rest is about
1 ms per region. The original answers in 3 ms because it serves a 4 KB
shell and draws the page in the browser, where the port renders it whole
on the server, so `GET /` now reuses a render while nothing the page shows
can have moved (the same query, journal sequence, settings, commits and
live text, within the same second): 2.5 ms on Rust and 2.3 ms on Nim
against the original's 3.1 ms, one later run of the same bench. A reused
page is the one a fresh render would give, which matters because the
first stream push only carries what changed since it. The set before that
was measured after the question kinds, the review team and the tokenizer
rules: against the previous set (9.0 KB per
model request, 331 KB of page), the request grew by 2.1 KB (tool
descriptions, among them the longer `ask` and `debug`, and the agent
list), and the page by 7 KB of card and preview code; turns are a little faster (77
against 85 ms on Rust), within the runs' spread. Each run starts the three servers fresh, one
after another. Memory is macOS's physical footprint (`footprint`, what
Activity Monitor shows: resident plus compressed pages, without clean
pages the system can drop), which holds steady across runs; RSS is kept
for comparison with the earlier tables, but it moves with page
compression (the Nim host's after-run RSS ranged from 12.5 to 37.7 MiB in
an earlier set). An Agel server's footprint falls after the turns because
the collector has by then reclaimed what boot left behind. The catalogue
refresh from pi.dev is off in the bench (`piCatalogUrl: "off"`), so it
measures the harnesses, not the network.

Against the previous table (221 ms boot, 12.7 KB page, 16.2 ms `GET /`,
73 ms text turn on the Rust host), the costs are the UI that now uses the
original's markup and stylesheet: the page is 40 KB of HTML and ships the
reference's compiled Tailwind (`web/ref.css`), the first render after boot
is about 100 ms, and every state poll renders more. Requests to the model grew from 7.8 to
9.0 KB over the same commits (more tools and agents listed). One slowdown
found here was a bug: the context window lookup scanned the 1347-model
catalogue on every call (57 ms, twice a page) because `or2` evaluates its
fallback; caching it brought `GET /` from 137 ms back to 22 ms.

Since the 53-extension run (149 ms boot, 26.4 MiB idle, 17.1 ms `GET /` on
the Rust host): Pi's 36 key providers, their 1347-model catalogue and model
families add about 55 ms of boot and 5 MiB. Two fixes in the same change
pay for part of that: registering a provider no longer re-sorts every
model group (5 ms each, 195 ms for 36 providers), and the model chip looks
a label up in its own provider instead of building every provider's list
(4 ms, twice a page), which brought `GET /` under the earlier 17 ms.
With 40 extensions, an earlier run measured
48 ms turns, 5.2 KB per call and 10.8 ms for `GET /` (Rust host). Before the extensions, UltimateAgel
booted in 70 ms with 6.0 MiB idle (Rust host), sent 4.0 KB per call and
served `GET /` in 4.8 ms. The extension files add parsed code and
closures, the page gained the panels, status items and composer buttons,
and the prompt gained the extensions' tools and text.

Notes on reading these:

- About 8 ms of every journal commit is the drive flush (`F_FULLFSYNC`),
  and a turn makes three to six commits; that is most of an Agel turn.
- The TypeScript Ultimate's memory is the supervisor, the core and its
  embedded Vite; its boot includes starting the supervisor and loading
  every extension. Its state directory includes SQLite databases and the
  lander's clone of the project.
- The TypeScript page is a static `index.html` and a 1.48 MB JavaScript
  app that renders in the browser; UltimateAgel renders HTML on the
  server, so its `GET /` does more work and its pushes carry HTML.
- Both send the system prompt and transcript on every call. The
  TypeScript prompt is larger because it carries its tool schemas and
  longer instructions.

**Cloud backups.** `REF=<clone> sh bench/ultimate-cloud.sh` runs each
server on its own GitHub-origin project, makes the same 20 one-reply
turns, then presses Back up now three times (timed from the request to the
committed backup), stops the server and restores: a verifying dry run,
then a full restore into a fresh home. All three back up to the original's
own stand-in for the Worker (`extensions/cloud/test/cloud-stub.ts`, served
over HTTP), so the port's uploads, commits with their parent rule and
restores are checked against the original's contract. Each Agel backup is
then restored by the original's own `scripts/restore.ts`, and the
original's backup by UltimateAgel. Medians of three runs:

| | Agel, Rust host | Agel, Nim host | TypeScript Ultimate |
|---|---|---|---|
| Back up now, three in a row | 613, 491, 505 ms | 622, 493, 496 ms | 160, 136, 142 ms |
| State before compression | 147 KB (database 135 KB, journal 12 KB) | 147 KB | 279 KB |
| Bytes uploaded (sealed chunks and manifest) | 6.0 KB | 6.0 KB | 43.5 KB |
| Restore, verifying dry run | 544 ms | 598 ms | 255 ms |
| Restore into a fresh home | 644 ms | 708 ms | 348 ms |
| Restored by the other Ultimate (20 turns) | the original: 376 ms, 20 of 20, 3 of 3 runs | the original: 343 ms, 20 of 20, 3 of 3 | UltimateAgel (import): 1159 ms, 20 of 20, 3 of 3 |

One Rust run had backups of 805, 2431 and 1173 ms; the others were within
50 ms of each other. A port backup writes the original's database first
(`export-durable`, then `sqlite3`) and seals in perl, so it takes about
500 ms against the original's 140. Restoring the original's backup in the
port starts a second Ultimate process to import the database.

The original seals and uploads inside its server process. The port has no
crypto in its hosts, so it runs one shell script: `tar`, `zstd`, then for
each object `openssl` for the AES blocks and the CTR stream and core perl
for the GHASH tag (`extensions/cloud-gcm.pl`), and a single `curl` with
`--next` for every PUT; the commit is one more `curl`. The objects are the
original's own: the same zstd, AES-256-GCM, AAD and manifest.
The port's payload is the original's database written from its state
plus its journal (147 KB, 6 KB uploaded after zstd); the original's is its
SQLite database (279 KB, 43 KB uploaded), which holds more per turn.

**The original's database.** `REF=<clone> sh bench/ultimate-durable.sh`
has each host run two turns (one with a shell call) against the scripted
endpoint and export its home with `ultimate export-durable`. The
TypeScript Ultimate then starts on the export as its own `state.sqlite`
and takes a third turn on @ultimate. Its request to the model carried
Agel's two turns, the shell call's `tool_call_id` and result, and the new
turn, and its database then held its answer. Three runs each:

| | Agel, Rust host | Agel, Nim host |
|---|---|---|
| Export (process start to file written) | 132–136 ms | 126–129 ms |
| Database (two turns, schema and indexes) | 116 KB | 116 KB |
| Continued in the TypeScript Ultimate | yes, 3 of 3 | yes, 3 of 3 |
| The original's model request for the third turn | 54.8 KB | 54.8 KB |

The scenario's home (a branch, a subagent, notes and the lander's
report) opens in the original's web UI with its own views: the branch
under @ultimate, the scout as an agent, read, edit, shell and workspace
calls as the original's steps, and the lander's report as a note.

**ShowMe.** `REF=<clone> sh bench/ultimate-showme.sh` runs ShowMe end to
end on each server with a scripted model: a message makes the agent start
a preview and ask about it, the brief agent rewrites the question, the
recorder saves a two-step route (press a control, expect the next one) and
the verify call replays it in headless Chromium. The original runs with its
own scripted model (`test/e2e/scripted-model.ts`) as its summary model and
agent model; it needs a branch to own the preview, so its run has one more
turn. Its route presses Show Inbox and Back to @ultimate, the port's
presses Extensions and Agents. One run each.

| | Agel, Rust host | Agel, Nim host | TypeScript Ultimate |
|---|---|---|---|
| Message to running preview | 120 ms | 127 ms | 3383 ms |
| Question to the recorder's first turn (brief included) | 89 ms | 88 ms | 46 ms |
| Save to passing replay (browser, page, both steps) | 3033 ms | 2889 ms | 7965 ms |
| Message to verified walkthrough | 3277 ms | 3141 ms | 11406 ms |

The original's preview is a second Ultimate (a node process that builds
its own clone), the port's a second Agel server. Both verify the way the
original does: no narration, a 600 ms stage pause, then each step's glide
and 350 ms dwell; the original's replay also loads its 1.48 MB app in the
frame. The port used to start a
recording on the next once-a-second tick; it now asks for that tick at
once (`tick-soon!`), which took the question-to-recorder time from 1.6 s
to under 0.1 s. The replay a person watches uses the original's pacing
(`runner.solid.tsx`, `player.solid.tsx`): a 300 to 700 ms glide, 350 ms on
the target, 1.2 s plus 50 ms a character to read each step, and the same
30 s, 10 s and 60 s waits, so a walkthrough plays for the same time on
both. The client code is `web/showme.js` and `web/showme-runner.js`, 14 KB
unminified, against 68 KB of TypeScript and Solid in the original's
`extensions/showme/`.

**A live task.** Same project (a `main.py` printing `area(6, 7)`), same
model (Claude Haiku 5.5 through Claude Code's login), same message: "What
does main.py print? Run it to check, then answer with just the output."
Each side runs as its web server on a fresh home, and the same bench client
(`bench/web-client.agel`) sends the message and times it to the answer;
three runs each, medians, ranges in brackets.

| | Agel, Rust host | Agel, Nim host | TypeScript Ultimate |
|---|---|---|---|
| Answer | `42` (3 of 3) | `42` (3 of 3) | `42` (3 of 3) |
| Send to answer | 3.3 s (2.7–4.8) | 2.8 s (2.8–3.0) | 3.7 s (3.5–4.3) |
| Model calls | 2 | 2 | 2 |
| Prompt tokens per call | about 6 800 | about 6 800 | about 20 000 |
| Output tokens, both calls | 76–186 | 94–194 | 101–114 |
| Cost at API prices, as reported | $0.00034 (0.00020–0.00041) | $0.00028 (0.00022–0.00035) | $0.00058 (0.00048–0.00429) |

The TypeScript reference's first run wrote its prompt to the cache
($0.00429); the later runs, and every Agel run, read most of it from there.
Both sides start Claude Code on a conversation's first message and keep it
warm for the next. Two settings make the Agel side match the original:
thinking is set as the original sets it (off on Haiku, adaptive at low
effort on Sonnet and Opus 5.5, a chosen effort otherwise), and Claude
Code's nonessential traffic is off. Without the latter, a post-turn summary
call held every result back by 1.5 s (the original never waits for it: its
relay ends a step when the API's message ends). Prompts are about 6 800
tokens because Claude receives a JSON schema for each of @ultimate's tools.

### Journal and boot

| | Rust host | Nim host |
|---|---|---|
| Commit (append and flush), mean over 10 000 | 8.2 ms | 7.7 ms |
| Replay, 1 000 entries (149 KB) | 19 ms | 17 ms |
| Replay, 10 000 entries (1.5 MB) | 168 ms (16 µs/record) | 153 ms (15 µs/record) |
| Boot on the 10 000-entry journal (`bootMs`) | 145 ms | 134 ms |
| Peak RSS, boot on 10 000 entries | 22.8 MiB | 22.4 MiB |

Commit time is the drive flush: `F_FULLFSYNC` on macOS, which both hosts
use. The CPU cost of a commit is about 0.6 ms.

Replay time grows linearly with the journal.

### Harness overhead per model turn

Each turn is one scripted reply with one `read` call, which takes two
commits. The scripted provider answers in about 0.2 ms, so the time below
is the harness itself.

| Turns in one conversation | 51 | 201 | 401 |
|---|---|---|---|
| Rust: wall per turn | 25 ms | 24 ms | 23 ms |
| Rust: CPU per turn | 5.5 ms | 6.7 ms | 7.5 ms |
| Nim: wall per turn | 22 ms | 23 ms | 24 ms |
| Nim: CPU per turn | 4.5 ms | 6.5 ms | 7.2 ms |
| Peak RSS (Rust / Nim) | 4.5 / 3.4 MiB | 5.3 / 4.0 MiB | 6.4 / 4.6 MiB |

About 15 ms of each turn is the two drive flushes. CPU still grows slowly
with conversation length, because the turn limit and the scheduler walk
the conversation's entries.

In the live runs, the harness took about 0.1 s of a 15–18 s turn pair; the
rest was the model.

**What measuring changed.** At 401 turns, prompt building took 4.0 s of
the 6.0 s CPU. The cause: each turn rendered the whole transcript again, at
about 20 µs per entry in the interpreter. Entries are append-only, so
`model.agel` now caches rendered entries and the joined transcript per
conversation. Prompt building at 401 turns fell from 4025 ms to 419 ms, and
CPU per turn from 14.9 ms to 7.5 ms. A check in `core-test.agel` pins the
cached transcript to a fresh render, including the over-budget path.

### Size and dependencies

| | UltimateAgel | Ultimate (TypeScript, `c6c568f`) |
|---|---|---|
| Harness source, web UI included | 3 331 lines of Agel (2 523 without comments and blank lines), of which 1 667 are the web server, renderer, Markdown, HTTP, built-in extensions and the `openai` provider; 448 lines of CSS and JavaScript (33 KB); 60 lines of agent and skill definitions | 6 301 (server) + 5 267 (lib) + 16 302 (web) lines of TypeScript and TSX, plus 98 665 in `extensions/`. The whole repository, tests included, is 149 686 lines of `.ts` |
| Runtime | One host binary: Rust `agel-host` 1.18 MB, or Nim `agel` 340 KB | Node.js (256 MB installed for 26.14.0) plus `node_modules` (664 MB) |
| Third-party packages | Rust: 4 crates (`libc`, `stacker`, `psm`, `cfg-if`). Nim: none (standard library only) | 42 direct dependencies, 427 packages installed |
| Host implementation | Rust: 1 366 lines (`agel-host`, event words included) over the shared `agel-core` crate. Nim: 1 717 lines for the whole language and host | — |

The two line counts are not like for like. The TypeScript lines include
features the Agel version leaves out (see Not ported), types, and a client
app that renders in the browser.

### Evaluator, before and after persistent lists

`bench/micro.agel` on the Rust host, in µs. Scale 4 means four times the
list and text sizes; `fib 25` is not scaled.

| Benchmark (scale 4) | Before (copying vectors) | After (persistent cons lists) |
|---|---|---|
| list-build-walk 8000 | 1 214 747 | 12 427 |
| list-reverse 8000 | 1 116 218 | 12 455 |
| text-join 8000 | 1 036 371 | 7 858 |
| map-fill-probe 1200 | 41 167 | 13 150 |
| merge-sort 4000 | 1 861 452 | 192 049 |
| fib 25 | 148 351 | 150 716 |

Before, `cons` and `cdr` copied the list, so list code was quadratic. After
the change, they are O(1). Step counts did not change, and call-heavy code
(`fib`) runs at the same speed.

The same benchmark on the Nim host, after the change:

- `fib 25`: 166 743 µs
- `list-build-walk 8000`: 12 968 µs
- `merge-sort 4000`: 186 364 µs

At these sizes, the Nim host runs within about 10% of the Rust host.
