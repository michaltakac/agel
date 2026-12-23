# UltimateAgel: parity audit against the original

Each of the original's 76 extension READMEs was read and every behaviour it describes searched for in the port. This page lists what the port lacks or has only in a much reduced form; it is the open half of the parity ledger, and `docs/ultimate-in-agel.md` should be read with it. Differences of UI framework, styling, internal architecture or wording are not listed.

**106 gaps: 19 large, 48 medium, 39 small**, in 63 of the 76 extensions. Each line gives the README's words and where the port was searched.

Large gaps first:

- ~~**plan**: no epic/task ledger~~ **closed**: epics, tasks, criteria, notes, verdicts, met, child links, the plan note and the card (`tests/plan.sh`).
- ~~**watchdog**: no automatic continuation~~ **closed**: continuations after 1, 5, 15 and 30 minutes with sleep awareness, reports with login hints and last step, @ultimate's own failure as a note, the last 20 in status (`tests/watchdog.sh`). The repeated-stall shortcut is not in.
- ~~**sounds**~~ **closed**: The opt-in 'sound of agents' (project activity played as music in chiptune, orchestra or crazy variants, with a demo) is missing.
- ~~**context**~~ **closed**: The context header does not open to a breakdown of the system prompt by section and tool, with token counts, shares and the context injected before the first input (memory brief, tally, compaction summary, fork history). Later context starts get no breakdown of their own. Now extensions/context.agel: a start header above the first input with the system prompt by section, the tools and injected context (memory brief, compaction summary), each with estimated tokens (3.5 chars/token) and share; the bar at the top opens to the same breakdown for the prompt now (`tests/context.sh`). Not in: fork history as injected context, a breakdown under later context starts.
- ~~**context**~~ **closed**: The pinned prompt has no change detection. There is no per-conversation baseline, no '1 section changed · +4' highlight, no diff since the baseline and no Dismiss. Mid-conversation system-prompt changes get no 'Reloaded / Restarted / system prompt' marker with a section and line diff. Now each top-level conversation keeps the prompts it ran with; a change is a Reloaded / Restarted / system prompt marker opening to the sections and tools added, changed or removed with token deltas and a line diff; the pinned bar lights up ("1 section changed · +4") with the changes since the baseline and Dismiss (`tests/context.sh`). The line diff lists removed and added lines, not an aligned diff.
- ~~**side-chat**~~ **closed**: The general side chat is reduced. It runs on the full 'ultimate' agent (so it can edit files) rather than a read-only side-chat definition with its own prompt and family. It never catches up on the source's later activity, and it has no 'caught up' lines. Now extensions/side-chat.agel runs the fork on agents/side-chat.md (the original's prompt; read, memory, search, fetch, bash, codemode, ui, side_chat_handoff; no edit or write), starts it from the source's last exchange and folds a "caught up" digest of the source's later entries into each turn (`tests/side-chat.sh`).
- ~~**side-chat**~~ **closed**: There is no side_chat_handoff tool for sending a brief to the source, a branch on screen or another standing agent by @name. The fork has no end: no X to end it, no ending after 20 quiet minutes, no summary card back to the source, and no new fork carrying the summary forward. Now `side_chat_handoff` sends a brief to the source, a branch (#N) or a standing agent (@name), with `#t` ending the chat after that turn; the X ends it now and 20 quiet minutes end it; a summary turn writes what was decided or left open as a note to the source without waking it; the next turn starts a new fork with that summary (`tests/side-chat.sh`). The window still lives in the right panel: no dock, pop out or floating window.
- ~~**tester**~~ **closed**: The test tool does not refuse non-test commands. It has no wait option, its runs do not survive a restart, and it writes no log file under <home>/tester/. Results do not pick out failing test lines (up to 20), and there is no 10-minute idle timeout (tester.idleTimeout). Now extensions/tester.agel refuses non-test and compound commands with what to do instead, keeps runs in the journal with a log at <home>/tester/run-N.log, reruns unfinished runs after a web restart, delivers the result once per waiting conversation (steering a busy one) with up to 20 failing lines, supports (test cmd #t) waiting until the end or a steer, and stops a run silent for tester.idleTimeout (600 s) (`tests/tester.sh`).
- ~~**automations**~~ **closed**: There is no agent-facing `automation` tool (events/list/create/update/pause/resume/run/run… Now `extensions/automations.agel` has the `automation` tool with all fourteen operations, receipts naming the next fire in UTC and from now, idempotent `key`, and a prompt section listing enabled automations (`tests/automations.sh`).
- ~~**automations**~~ **closed**: Triggers are limited to every/afterIdle/beforeBudget. Missing: cron schedules with a timez… Now cron (five fields, lists, ranges, steps, Sunday 0 or 7, optional zone), `at`, `in`, `every`, domain-event triggers with `where` (conversations.finished/created, landing.landed/failed, automations.fired/escalated) and context conditions with re-arm and cooldown are in. Not in: `idleFor`.
- ~~**automations**~~ **closed**: Script automations are absent: no watcher agent that writes and repairs a `run` script, no… Now a script automation briefs the shipped `watcher` (the original's), supervises `run` with AUTOMATION_ID/AUTOMATION_STATE, parses FIRE/DONE, keeps output.log, relaunches on open, wakes the watcher on failure and escalates on the third, or when the watcher ends its turn mid-repair. Not in: named secrets, project automations under .ultimate/automations.
- ~~**automations**~~ **closed**: No fresh prompt-run conversation per fire, no subscribers or automations.fired/finished in… Now each fire with a prompt starts a run conversation (kind automation, "name · HH:MM"), skips a fire beside a running one, keeps the last 50 runs, wakes subscribers with automations.fired/finished, escalates and pauses on the seventh fire in an hour. Not in: the Automations tab redesign and sidebar list; the existing panel still shows only settings automations.
- ~~**codemode**: scripts cannot call tools~~ **closed**: `(tool (list 'name arg ...))` runs the conversation's own tools from a script, replaying earlier results, waiting on asynchronous ones (`tests/codemode.sh`).
- **read-aloud** (partial): Read-aloud is only the browser voice reading the message's raw innerText. Missing:
- **dictation** (partial): Dictation has no recording-and-transcription pipeline: no MediaRecorder, no OpenAI gpt-4o-mini-transcribe, no local transcriber command, no streaming words, no 5-minute cap, no Cancel button, elapsed clock or level hairline, no settings cog (shortcut, Hold/Tap, sound cues), and no mic in Side chat. The default shortcut also differs: the composer placeholder names ⌘⇧Space, but the key bound is ⌘D.
- **goal** (partial): Most of the goal model is missing: criteria with met/failed (blocked after 3 failed tries), structured decide (question, picked, reason, conversation, images), propose with a 'Start this goal' card, pause/resume ('Waiting on you'), the 30-minute Goal reminder automation, and the goal.report card listing every decision. Now extensions/goal.agel has the goal tool (criteria, decide with question/picked/reason/conversation, met, failed with blocked after 3, finish met|blocked, pause/resume, propose), a Start this goal card, goal N numbering, a goal note with @ultimate's input only when it changed or a reminder fired, a "Goal reminder · goal N" automation every 30m that pauses, resumes and is deleted with the goal, a report entry on finish or End hands-off, and the Hands-off status mark and popover (`tests/goal.sh`). Still missing: decision images, the report card's per-decision screenshots, the lineage.rewound note restore.
- ~~**messages**: no `message` tool~~ **closed**: `(message to text [steer])` with the original's refusals, steering, queueing, waking and reopening; `tests/messages.sh`. Images are not forwarded yet.
- ~~**subagents**: foreground start only~~ **closed**: background start, message/steer, wait, list, stop (`tests/messages.sh`), worktree isolates with land and discard (`tests/isolate.sh`).
- ~~**lineage**~~ **closed**: "Go back to here" (rewind) is missing: no rewindPreview dialog, no rewind action, and no folded "N steps set aside". Now extensions/rewind.agel: a Go back action on each agent message of a non-root conversation opens a dialog with the steps set aside, the files that path wrote with line counts, the commits since and the conversations built on it; going back leaves those entries out of the model's transcript (the journal keeps them; Claude Code sessions start fresh) with one lineage.rewound note, optionally summarized by the model, folds them into "N steps set aside · show", marks dependents "Built on a rewound path", and refuses roots, busy conversations, points before the newest compaction and points with nothing after them (`tests/rewind.sh`, which checks with the scripted `@saw:` reply that the model no longer sees the path). Files touched come from write/edit calls only, not bash.

## acp

- **moot**: the original removed this (v2026.12). The composer has no controls for the ACP agent's own model, mode or thinking options.
  - README: "Use the composer controls to select the model, mode or thinking options Antigravity provides."
  - Port: extensions/acp.agel has no session/set_mode or set_model handling. The port doc itself says 'No composer controls for the agent's own modes and models'.

## activity

- **closed** (medium): The Activity tab should be a project event feed: landings, branches, roots, notices, failed checks, backups and escalations, with error and warning tints, a problem count, kind chips, a 24h/7d/all range and Load older paging. Now `extensions/activity.agel` writes durable `(feed at kind conv level text extra)` records to the journal: landings (title, commit, target), branches (and the conversation they forked from), roots, notices (a failing extension hook, the same text at most once in ten minutes), failed lander checks, finished or failed backups, and automation escalations. The tab lists them newest first, with red or amber edges and tints, a problem count that switches to the problems filter, kind chips (all, landed, branches, problems), a 24h/7d/all range (7d default), Load older (50 more), and `System ↗`; both choices are kept per page. `tests/activity.sh` on both seeds, including a restart. Still different: the landing row shows the commit and target, not a commit count linking to Review; notices come only from failing hooks (the port has no extension notice API); and journals from before this change have no feed records.
  - README: "what happened in the project, newest first, from the durable event log"
  - Port: web.agel:967 render-activity only lists the last 30 raw entries across conversations as '#c role · first line'. A search for problems/Load older/landed/range chips found nothing. The 'Show recent activity' command exists (web.agel:1037) but opens this reduced list. The system-surface event log (web.agel:724+) is a different feature.

## antigravity

- **moot**: the original removed this (v2026.12). The antigravity tool always waits in the foreground, cannot continue a conversation and does not report the stop reason or token usage.
  - README: "`antigravity { task, conversation?, wait? }` ... Pass the Ultimate ACP conversation id as `conversation` to send another task"
  - Port: extensions/acp.agel:237-246 deftool "antigravity" takes (antigravity task) only. It memoizes a new child per call and polls until it answers (subagent-answer). There is no conversation/wait argument and no result input.

## attachments

- **small**: Attachments are never cleaned up after 30 days, and the 8 MB limit isn't enforced. The reference is a raw '[attached: path]' line in the composer text, with no size, MIME type or file chip.
  - README: "Each time the harness opens, folders older than 30 days are deleted."
  - Port: extensions/attachments.agel writes .ultimate/attachments/<ms>-<name> and appends '[attached: <path>]' to the textarea. rg found no retention/cleanup, no size check (8 MB appears only in a button title) and no chip rendering for 'attached'.

## automations

- **closed**: There is no agent-facing `automation` tool (events/list/create/update/pause/resume/run/runs/log/abort/escalate/subscribe/unsubscribe/delete). Agents cannot create or manage automations at all; they exist only as settings entries plus two built-ins. Now `extensions/automations.agel` has the `automation` tool with all fourteen operations, receipts naming the next fire in UTC and from now, idempotent `key`, and a prompt section listing enabled automations (`tests/automations.sh`).
  - README: "One `automation` tool and session ledger"
  - Port: rg 'deftool "automation' finds nothing. ext.agel:222-266 reads automations only from settings "automations" and the defaults. Only automation-run and automation-toggle actions exist (server.agel:407-408).
- **closed**: Triggers are limited to every/afterIdle/beforeBudget. Missing: cron schedules with a timezone, one-shot `at`/`in`, domain-event triggers with `where` filters, and context conditions on any conversation with re-arm, cooldown and idleFor. Now cron (five fields, lists, ranges, steps, Sunday 0 or 7, optional zone), `at`, `in`, `every`, domain-event triggers with `where` (conversations.finished/created, landing.landed/failed, automations.fired/escalated) and context conditions with re-arm and cooldown are in. Not in: `idleFor`.
  - README: "`cron "0 9 * * 1-5" Europe/Vienna`: five fields"
  - Port: rg 'cron' finds nothing. automation-due? in ext.agel:249-261 handles only "every", "afterIdle" and "beforeBudget" (fixed 1 h cooldown, @ultimate only).
- **closed**: Script automations are absent: no watcher agent that writes and repairs a `run` script, no FIRE/DONE stdout protocol, no escalation after three failures, no AUTOMATION_STATE folder, no per-script secrets, and no project automations under .ultimate/automations/<slug>/. Now a script automation briefs the shipped `watcher` (the original's), supervises `run` with AUTOMATION_ID/AUTOMATION_STATE, parses FIRE/DONE, keeps output.log, relaunches on open, wakes the watcher on failure and escalates on the third, or when the watcher ends its turn mid-repair. Not in: named secrets, project automations under .ultimate/automations.
  - README: "a `watcher` agent writes an executable `run`, tests it by hand until one check succeeds"
  - Port: rg 'FIRE|AUTOMATION_STATE|automation.json' finds nothing. No watcher agent in agents/. The only 'watchers' are forest.agel's run-completion watchers.
- **closed**: No fresh prompt-run conversation per fire, no subscribers or automations.fired/finished inputs, no run ledger (last 50 runs), no seventh-fire-in-an-hour auto-pause, and no per-automation agent/model/thinking. A fire just sends a text input to the target conversation. Now each fire with a prompt starts a run conversation (kind automation, "name · HH:MM"), skips a fire beside a running one, keeps the last 50 runs, wakes subscribers with automations.fired/finished, escalates and pauses on the seventh fire in an hour. Not in: the Automations tab redesign and sidebar list; the existing panel still shows only settings automations.
  - README: "`prompt` starts a fresh run conversation per fire, labelled `automation`"
  - Port: fire! (ext.agel:262-263) commits 'fired and calls (input target prompt). The panel (web.agel:974-980) shows only armed/off, Run now and Turn on/off: no Edit, no New form, no runs list.

## browser

- **medium**: Screenshots never reach the model as images. The agent only gets a file path, so it cannot look at the page as the README requires. The screenshot tool also lacks the selector, fullPage, theme, waitMs and save-path options.
  - README: "After UI changes, inspect the returned image rather than assuming the page renders."
  - Port: extensions/browser.agel:12-24: screenshot returns 'Saved <file> (NB)' text and takes only url, width and height. A search for image/base64/input_image in tools.agel, model.agel, loop.agel, claude-native.agel and openai.agel finds no image content blocks. claude-native passes --tools "", so Claude Code's own Read is off too. png-data-uri is used only for the reel UI. Chromium lookup skips ULTIMATE_CHROMIUM and Playwright caches.

## classify

- **small**: In codemode, classify bypasses the 15-minute 401/402/403 pause: it neither checks nor records the pause. There is no 1,000-calls-per-script cap and no usage line (calls, input tokens, estimated cost) at the end of the result.
  - README: "A 401 (rejected key), 402 (out of credits) or 403 (forbidden) pauses both script and service calls for that key for 15 minutes."
  - Port: extensions/classify.agel classify-sandbox calls curl directly and signals on non-200, with no classify-pause check or commit. Only classify-async (the service path) honours the pause. rg 'usage line|inputTokens|1000' in codemode-lib.agel and classify.agel: none.

## claude-code

- **small**: The CLI executable and config directory cannot be overridden (PI_CLAUDE_CODE_COMMAND / PI_CLAUDE_CODE_CONFIG_DIR), and there is no per-conversation environment hook.
  - README: "`PI_CLAUDE_CODE_COMMAND` selects the CLI executable, `PI_CLAUDE_CODE_CONFIG_DIR` its config directory."
  - Port: claude-native.agel:106 hard-codes 'claude' after env CLAUDE_CODE_DISABLE_AUTO_MEMORY=1. rg PI_CLAUDE_CODE finds nothing.

## codemode

- **closed**: Scripts cannot call the conversation's tools (`tools.<name>(args)`), so code mode cannot chain or parallelise tool calls or filter their outputs. `tools.action`, `tools.tell` and `tools.mcp` are absent too. The sandbox only reads the journal. Now `(tool (list 'read "a.txt"))` in the sandbox stops the script; the host runs the tool with the conversation's permissions (codemode itself refused), waits on asynchronous ones such as subagent, and reruns the script with the results, which earlier calls return in order; a failed call signals tool/failed; a request a catch-all handler swallowed still counts; at most 200 calls (`tests/codemode.sh`). Calls run one at a time, not in parallel.
  - README: "`await tools.<name>(args)` calls the conversation's tools whose `callers` include `tools`"
  - Port: tools.agel:168-190: codemode evals Agel with prelude + codemode-lib.agel (entries, recent, search, conversations) plus defcodemode extras. The only extra is classify (extensions/classify.agel:71). No tool dispatch from the sandbox.
- **partial** (medium): The introspection API is missing: system, projects, uiState, extensions, catalogue, apis/api, trace/traceTree, taskGraph, models, agents and doc. So are cross-chapter and cross-project reads, and store/load persistence across scripts. Now `extensions/codemode.agel` answers `(system)`, `(projects)`, `(ui-state)`, `(extensions)`, `(catalogue)`, `(apis)`, `(api name)`, `(trace opts)`, `(trace-tree id)`, `(task-graph)`, `(models)`, `(agents)`, `(events opts)`, `(doc kind)`, `(entries-of id opts)`, `(search-in text opts)` and `(conversations-of opts)`, with `limit`, `before`, `after`, `kinds` and `full`; `extensions/trace.agel` records tool, model, action and slow or failed reactor calls with timings, parents and errors, kept across a restart; a `"project"` option reads another running project (by folder name, or a URL in settings `remotes`), read-only and at most 1 MB; `(store key value)` and `(load key)` keep a finished script's values (`tests/introspect.sh`, against a second instance of the port on this machine). Not in: the catalogue lists what each extension registers, because the port has no service APIs with needs and wants; every reactor call is not recorded, only those that fail or take 20 ms; a turn's cost in `entries`; finding a project through the cloud register; other machines were not tried; chapter reads, which the original dropped.
  - README: "ultimate.trace(query) and traceTree(id): recorded service, action, reactor, tool and model calls"
  - Port: codemode-lib.agel has only journal-records, all-entries, entries, recent, search and conversations. rg 'traceTree|taskGraph|(store |chapter' in codemode code finds nothing.
- **closed** (small): Codemode calls get no one-line past-tense summary (fixed line or summary-model line with an effect marker), and no codemode.summarized event. Now a script without a call or with one read gets a fixed line, any other asks the summary model with only each call's name, scrubbed arguments and error, and the `codemode-summary` record holds the line and whether it changed something; the card leads with it, ◆ for a change (`tests/introspect.sh`, the scrubbing in `tests/core-test.agel`).
  - README: "Every finished or failed codemode call gets at most one past-tense line"
  - Port: rg 'codemode.summar|summary line' finds nothing. The web.agel:237 card treats codemode like read/bash.

## coding-tools

- **closed** (medium): Missing bash features: interruptible calls (a queued steer ends the wait), background: true process groups (pgid and log, stopped when the conversation is concluded, an exit report sent back as input), and a per-call Cancel button on a running bash card. Now `extensions/coding-tools.agel`: `(bash command seconds interruptible)` ends on a steering message with its output so far and refuses commands that change things; `(bash command background)` answers at once with the group id and log, sends its exit code and last 20 lines as an input, stops on conclude and on a restart (which leaves a note), and keeps a landing open while it runs; the × on a running card cancels the command and the run goes on (`tests/coding-tools.sh`). A background command counts only in the web server: `run` mode ends without waiting for it.
  - README: "A bash call with `background: true` (dev servers, watchers) starts the command in its own process group"
  - Port: tools.agel:133-170: bash takes only (command [timeout-seconds]), with no interruptible, background or cancel. A search for interruptible/background/'Cancelled by the user' finds nothing. extensions/tester.agel 'test' runs a command in the background, but it is fire-and-forget: no pgid or kill handle, no stop on conclude, and it is meant for commands that end.
- **closed** (small): No durable record of each commit made through bash (sha, parents, repo, worktree, branch, subject, rewrittenFrom), so the link from commit to conversation lives only in the trailer. Now the hooks of each bash call note the commits made in its worktree and a `committed` record keeps each, an amend or rebase with the commit it replaced; fixture repositories are neither attributed nor recorded, and the repository's own hooks of every kind still run (`tests/coding-tools.sh`). The newest 500 are kept in state, all of them in the journal.
  - README: "Each commit made through `bash` is also recorded as the durable event `coding-tools.committed`"
  - Port: extensions/commit-trailer.agel installs only a prepare-commit-msg hook for the trailer. A search for post-commit/post-rewrite/committed/rewrittenFrom finds no event or record.

## context

- **closed** (large): The context header does not open to a breakdown of the system prompt by section and tool, with token counts, shares and the context injected before the first input (memory brief, tally, compaction summary, fork history). Later context starts get no breakdown of their own. Now extensions/context.agel: a start header above the first input with the system prompt by section, the tools and injected context (memory brief, compaction summary), each with estimated tokens (3.5 chars/token) and share; the bar at the top opens to the same breakdown for the prompt now (`tests/context.sh`). Not in: fork history as injected context, a breakdown under later context starts.
  - README: "opens to the agent's definition, the system prompt section by section, the tools with their schemas, and the context injected before the input"
  - Port: extensions/context.agel (29 lines) shows one line (agent, model, tool count, prompt size in bytes) and a dialog that dumps the whole system-prompt text in a <pre>. No per-section or per-tool tokens or shares, and no injected-context rows. web.agel render-agent-bar shows tools, skills and a context bar and nothing else.
- **closed** (large): The pinned prompt has no change detection. There is no per-conversation baseline, no '1 section changed · +4' highlight, no diff since the baseline and no Dismiss. Mid-conversation system-prompt changes get no 'Reloaded / Restarted / system prompt' marker with a section and line diff. Now each top-level conversation keeps the prompts it ran with; a change is a Reloaded / Restarted / system prompt marker opening to the sections and tools added, changed or removed with token deltas and a line diff; the pinned bar lights up ("1 section changed · +4") with the changes since the baseline and Dismiss (`tests/context.sh`). The line diff lists removed and added lines, not an aligned diff.
  - README: "a later change lights the pin up (`1 section changed · +4`) and opens to the changes since the baseline above the breakdown, and **Dismiss**"
  - Port: web.agel:569 renders data-ui="pinned-prompt" as a static bar. rg for 'section changed', 'Dismiss', 'context.seen', diff of the prompt: nothing in context.agel or web.agel.
- **closed** (medium): Nothing marks a response that rebuilt the prompt cache. The README's amber line says what was written fresh, what was still read, and why (prompt change, model switch, expired cache). Now each model call's usage is kept as a step (entry, time, chosen model, input, cache read, cache write, prompt version), and a reply whose call read under half the previous prompt from the cache while writing 5000+ tokens fresh gets the original's amber line above it: `cache rebuilt · 21.2k written · 0 of 20.4k read · <cause>`, the cause being a system prompt change, a model switch, an expiry after the idle time, or a change to earlier context; the call after a compaction is skipped (`extensions/context.agel`, `defabove`). Checked in `core-test.agel`; the 1-hour cache TTL is not distinguished (5 minutes is assumed).
  - README: "A response that rebuilt the prompt cache gets a quiet amber line above it: what it wrote fresh, what it still read"
  - Port: rg -i 'cache rebuil|rebuilt|wrote fresh|cache-rebuilt' over *.agel: no hits.

## conversations

- **closed** (medium): Concluding only flips a status. It does not stop the tree's sessions and tasks, stop previews or release checkouts. Input to a concluded conversation does not auto-resume it, and users have no conclude/resume/rename actions. Now concluding stops every run in the tree, fires a `conclude` hook (the instance extension stops the conversation's previews), and removes clean, landed checkouts while keeping any with work. Input that starts a run in a concluded conversation resumes it and its concluded ancestors. Conclude, Resume and Rename are in the sidebar row menu. `tests/row-menu.sh` on both seeds covers the checkouts and the resume; preview stopping on conclude is not covered by a test.
  - README: "It then stops the tree's previews ... and frees checkouts ... Returns `{ concluded, stopped, previews, kept }`."
  - Port: forest.agel:220-229 conclude commits 'status concluded' and a tally line, and refuses non-branches. There is no abort, preview stop or workspace release, and no user-facing action route (see the /api list in server.agel and web.agel).
- **closed** (small): A definition's `summaries: false` (setAutomaticSummaries) does not turn automatic titles and summaries off, and there is no per-conversation summary history (`summaries` action). Now both are in `extensions/summaries.agel`: the definition field stops every request for its conversations (`tests/summaries.sh`), and the `summaries` action answers what they said over time, newest first, at most 50. The action has no test and no view in the page.
  - README: "so is every conversation a definition with `summaries: false` configures"
  - Port: extensions/summaries.agel never reads a definition's "summaries" field. rg 'summaries"' only hits families.agel. There is no summaries history action.

## debug

- **moot**: the original removed this (v2026.12). The debug tool has no filtered event query, reactor cursors, catalogue, call trace or contract listing. Codemode has these reads now (see codemode), and the port's `debug` stays as it was.
  - README: "`trace { trace?, conversation?, since?, until?, limit? }` — recorded service, action, reactor, tool and model calls"
  - Port: extensions/debug.agel offers inflight, records [n] (the last n raw journal records, unfiltered), choices, automations, extensions, conv, models and agents. There are no events, reactors, catalogue, trace or api operations.

## diagrams

- **closed** (medium): Only flowcharts are drawn, and only as a list of boxes with their outgoing edges. Sequence, state, class and ER diagrams fall back to source. Now `extensions/diagrams.agel` draws flowcharts and state diagrams (boxes with their labelled edges, `[*]` as a dot), sequence diagrams (participant boxes, lifelines, solid and dashed arrows with their text, notes, loop/alt/opt dividers, self-messages), class diagrams (a box per class with members under a divider, relations in words) and ER diagrams (entity boxes with attributes, relationships with cardinality in words); other kinds and anything it cannot parse keep the source. Checked in `core-test.agel` on both seeds. The layout is the port's own (flowcharts are listed, not laid out on a grid as lovely-mermaid does), and pie, gantt and other kinds are not drawn.
  - README: "flowcharts, sequence, state, class and ER diagrams, and a few more"
  - Port: extensions/diagrams.agel parses only graph/flowchart edge arrows (-->, ---, ==>, -.->). The port doc says 'Flowcharts only'.

## dictation

- **partial** (large): Dictation has no recording-and-transcription pipeline: no MediaRecorder, no OpenAI gpt-4o-mini-transcribe, no local transcriber command, no streaming words, no 5-minute cap, no Cancel button, elapsed clock or level hairline, no settings cog (shortcut, Hold/Tap, sound cues), and no mic in Side chat. The default shortcut also differs: the composer placeholder names ⌘⇧Space, but the key bound is ⌘D. Now partial: extensions/dictation.agel records with MediaRecorder (webm/Opus, mp4 on Safari) with Cancel, an elapsed clock and Stop, a voice-level hairline, Escape to cancel, a 5-minute cap, Ctrl/⌘+Shift+Space, a cog with Tap/Hold and sound cues (rising and falling tones), and inserts at the cursor with spacing, unsent. Takes go to /api/transcribe and are transcribed in the background by the local command from "dictation": {"command"} in the user's settings.json (path as the last argument; non-zero exit, empty output or 120 s fail the take) or by OpenAI gpt-4o-mini-transcribe with the OPENAI_API_KEY secret (key on stdin); 8 MB limit; without either the mic is dimmed and says why (`tests/dictation.sh`). Not in: streamed words with the pause segmenter and durable segments, the Side chat sink, the shortcut picker, the Pi openai provider key.
  - README: "Transcription is the `transcribe` action ... posts the audio to OpenAI's documented ... audio/transcriptions"
  - Port: extensions/dictation.agel (20 lines) only toggles the browser's webkitSpeechRecognition from a mic button bound to mod+d, and alerts when the browser has none. A search for transcri/MediaRecorder/shift+space/cues outside screen-recorder finds nothing. web.agel:542 placeholder says 'tap ⌘+⇧+Space to dictate'.

## dream

- **closed** (medium): The dream branch does not run the six passes as dream-pass subagents. The port's dream skill is one short memory/to-do pass and has no journal with per-pass proposals. Now the dream request tells @ultimate to brief the branch with "For the dream branch" in ultimate/skills/dream/SKILL.md (the original's procedure and its six passes, adapted to the port's tools); the branch runs memory, failures, tools, corrections, codify and project as dream-pass subagents and answers with three learned lines, a journal per pass and a Decisions: block (`tests/dream.sh`). Running the same agent several times in one subagent call now starts a child for each.
  - README: "which runs the six passes as `dream-pass` subagents (`agents/dream-pass.md`) and answers with its journal and a `Decisions:` block"
  - Port: agents/ has no dream-pass.md. skills/dream/SKILL.md (20 lines) has @ultimate read recent entries, update memory and add to-dos. rg for 'dream-pass' and 'passes' finds nothing.

## fast

- **small**: Fast mode does not apply to the ChatGPT/Codex login provider (the README's main case, `openai-codex/...`). Only the local openai provider body and the anthropic body are patched.
  - README: "{ "fastModels": ["openai-codex/gpt-6.1-sol"] }"
  - Port: extensions/fast.agel wraps only openai-body (openai.agel) and anthropic-body. codex-body in extensions/subscriptions.agel:79-85 never gets service_tier. rg 'priority' finds only fast.agel.
- **small**: Three pieces are missing: the composer toolbar **fast** toggle, applying an agent definition's `fast: true` frontmatter per conversation, and rejecting non-OpenAI entries with a notice.
  - README: "The composer toolbar shows a **fast** toggle while an `openai-codex/` ... model is selected"
  - Port: layers.agel:66 accepts a "fast" frontmatter key but nothing reads it (rg '"fast"'). There is no toggle in web.agel. fast-model? is a plain member? check.

## goal

- **partial**: Most of the goal model is missing: criteria with met/failed (blocked after 3 failed tries), structured decide (question, picked, reason, conversation, images), propose with a 'Start this goal' card, pause/resume ('Waiting on you'), the 30-minute Goal reminder automation, and the goal.report card listing every decision. Now extensions/goal.agel has the goal tool (criteria, decide with question/picked/reason/conversation, met, failed with blocked after 3, finish met|blocked, pause/resume, propose), a Start this goal card, goal N numbering, a goal note with @ultimate's input only when it changed or a reminder fired, a "Goal reminder · goal N" automation every 30m that pauses, resumes and is deleted with the goal, a report entry on finish or End hands-off, and the Hands-off status mark and popover (`tests/goal.sh`). Still missing: decision images, the report card's per-decision screenshots, the lineage.rewound note restore.
  - README: "`criteria {criteria}` writes what done means ... `met {n}` and `failed {n}`: a criterion is blocked after 3 failed tries"
  - Port: extensions/goal.agel: only (decide text) and (goal-done summary), plus a text dialog and status chip. Decisions are plain strings. A search for criteria/propose/reminder/report/pause in goal.agel finds nothing. Ended goals go into st 'goals, which nothing renders.

## health

- **closed** (medium): Health is per session, in memory, and counts only the instance's provider. It does not classify failures: auth failures should mark failing at once, capacity and request errors should be ignored, transient failures need 3 in a row or a 5-minute streak, and billing should be its own cause. Nothing is kept in ~/.ultimate/health.json across homes, so it is lost on restart. Now health is kept per machine in `<user dir>/health.json` (lastOk, lastFail, lastUsed, error, lastAuth and the newest three billing and transient failures), per provider of the conversation's model, and survives restarts. Failures are classified by their text: auth warns at once ("login is broken"), capacity and request are kept as the last error only, transient warns at the third in a row or at a 5-minute streak, billing counts like transient with its own cause ("needs credits"); failures older than a day stop counting; a success ends it; a login or logout in the Logins dialog resets the provider; a state change broadcasts a `health` event. `tests/health.sh` on both seeds (with a new `@fail:N:TEXT|REPLY` script directive). The 5-minute streak and billing cause are not covered by the test.
  - README: "**auth** (401, 403, `invalid_grant`, `authentication_error`, `revoked`, …) turns the provider `failing` at once"
  - Port: extensions/health.agel (17 lines): an in-memory *health* dict keyed by the global *provider* (not the failing conversation's provider). It counts system entries that start with 'The model failed' and warns at 2. It does no classification and writes no file.
- **small**: There is no cause for the setup item to report (auth, billing or transient, with the renew origin). No health.changed event is emitted, and a login or logout does not reset the provider to unknown.
  - README: "A write that flips a provider's state (`ok`, `failing`, `unknown`) emits `health.changed`"
  - Port: rg 'health' outside health.agel: only catalogue model names. subscriptions.agel logout! and the login flows never touch health. The status item reads only '<provider> is failing'.

## inbox

- **small**: Missing: card links ("card 125" / "message 125" in transcripts linking to the card), the app icon badge (setAppBadge), the `preview` tag with Open preview, and the zero state's list of questions answered today.
  - README: ""card 125", "card #125" or "message 125" in any transcript ... links to that message when it went to the user"
  - Port: rg -i for setAppBadge, 'card #', 'answered today' and 'Open preview' across *.agel and web/*.js finds nothing. web.agel:634 zero state shows only 'Nothing waits on you.' and Back to @ultimate. inbox-entries tags every question 'question'.

## info

- **small**: The Info tab lacks the conversation's usage, code state (sha, dirty, build, 'core changed · restart pending'), process uptime and restart, machine, the lander queue and checkout counts, context files, click-to-copy paths and collapsible sections.
  - README: "code (branch, sha, dirty, build, "core changed · restart pending"), execution environment, machine, process (uptime, generation, restart)"
  - Port: extensions/info.agel shows conversation, checkout, branch, model, host, project, state, journal, clone and extension count. The System Instance tab (web.agel:692-706) adds generation, tools, agents and skills, but nothing reads sha/dirty, uptime, usage or context files.

## instance

- **medium**: The title-bar preview switcher (`2 previews ▾`) that shows a preview's UI in a frame is missing, as are the loopback-link chips (brand/grey dot, 'Not running'). Previews only open as plain links in a new tab.
  - README: "Choosing a preview shows its whole UI in a frame below the title bar"
  - Port: rg 'iframe' finds only the showme player. extensions/instance.agel's panel lists URLs with target=_blank. No link renderer for loopback ports.
- **medium**: Previews are not git-sandboxed: there is no preview branch, no push-rewriting preview.gitconfig and no reference-transaction hook. Previews also start with no `subagent`/`home`/`model` arguments.
  - README: "every push there is rewritten to a transport that does not exist, and a reference-transaction hook refuses changes"
  - Port: instance.agel start-instance! spawns the host with --project and --home only. The tool takes only start/stop/list/logs with an optional url. rg 'preview.gitconfig|reference-transaction' finds nothing.
- **small**: Temporary preview homes are never removed: no cleanup on stop, no startup sweep of dead homes, and no previews.json record of stopped previews that survives restarts.
  - README: "stop and host shutdown remove tool-created temporary homes, their registered Git worktrees"
  - Port: instance.agel creates <home>-instance-<ms> (optionally via cp -R). stop-instance! only proc/close and drops it from *instances*. No rm, sweep or previews.json.

## keep-warm

- **closed** (small): Keep-warm pings are not held while Ultimate is paused, including a rate-limit pause. Now warm-hold holds every Claude Code ping ("Held: Ultimate is paused" in the popover) and the anthropic 4-minute ping stops while paused, by Pause or a rate limit, as tests/keep-warm-pause.sh checks on both hosts; the test reads the hold from the popover rather than observing a ping that would otherwise have fired, and the anthropic path is untested.
  - README: "Sends nothing while Ultimate is paused (`PauseApi`, which a rate limit also sets)"
  - Port: extensions/keep-warm.agel:64-77 warm-hold checks session, error, timing, concluded, running and provider, but never paused?. The tick and waiting hooks at lines 119-120 and the anthropic tick have no pause check. A search for 'paused' outside pause.agel shows only status.agel and classify.agel.

## lineage

- **closed** (large): "Go back to here" (rewind) is missing: no rewindPreview dialog, no rewind action, and no folded "N steps set aside". Now extensions/rewind.agel: a Go back action on each agent message of a non-root conversation opens a dialog with the steps set aside, the files that path wrote with line counts, the commits since and the conversations built on it; going back leaves those entries out of the model's transcript (the journal keeps them; Claude Code sessions start fresh) with one lineage.rewound note, optionally summarized by the model, folds them into "N steps set aside · show", marks dependents "Built on a rewound path", and refuses roots, busy conversations, points before the newest compaction and points with nothing after them (`tests/rewind.sh`, which checks with the scripted `@saw:` reply that the model no longer sees the path). Files touched come from write/edit calls only, not bash.
  - README: "The message action **Go back to here**, on any stored message of a non-root conversation, opens a confirm dialog"
  - Port: rg -i for rewind, rewound, 'set aside' and 'Go back' across *.agel, extensions/*.agel and web/ui.js finds nothing.
- **closed** (medium): No catch-up note when an idle conversation resumes: it is not told about new target commits that overlap its checkout, or about its behind count. Now an idle branch that gets input first gets a note (`extensions/catchup.agel`): "N new commits on main overlap your checkout", each commit with its sha, subject, `#conversation` from the trailer and the overlapping paths, then its checkout's behind count. Changed files are the checkout's diff from the target plus untracked files, or in the shared checkout the files its edit and write calls touched; its own commits are left out; nothing new, no note. The baseline is set when the branch is made and advanced at each input that reaches it idle. `tests/catchup.sh` on both seeds. The original also gives other top-level conversations a list of up to 30 commits; the port has no such conversations besides @ultimate, which gets none in both.
  - README: "When an idle top-level conversation gets input, a note about new target commits goes in before it."
  - Port: rg -i for 'overlap', 'new commits on' and 'catch-up' finds nothing. There is no lineage.seen baseline in forest.agel or lander.agel.
- **partial** (small): The Memory surface has no filter, no expandable row with source, and no trash/forget. memory `query` is a substring match over index lines, not a topic search that returns full memories. Now the surface has a filter, the count and the index's size, rows that open to the body and a source linking its conversation, and a trash icon that calls `forget`; `remember` takes a source; `(memory read slug ...)` answers whole memories and `(memory query "topic")` the ones about it in full (`tests/handoff.sh`). The topic search counts shared words; the original asks its classifier.
  - README: "with a filter, the count and brief size ... A row expands to its body and source; its trash icon calls `forget`."
  - Port: web.agel:841-870 render-memory shows grouped items with slug, line, date and body; there is no filter input, forget control or source. forest.agel:110-114 memory-read filters index lines with contains?. rg 'forget' finds nothing.
- **moot**: the original removed this (v2026.12). The root History page has no read-only banner ("You're reading the project's history", Open in Zed, GitHub link, Back to @ultimate).
  - README: "Its composer is replaced by one banner, "You're reading the project's history", with **Open in Zed**"
  - Port: rg -i for "reading the project's history", zeditor and 'Open in Zed' finds nothing. render-composer (web.agel:520) has no root case.

## manager

- **medium**: No project setup decision in the Extensions panel: no 'Use this project's setup' (decide), no adopt-project-setup, and no user vs project scope for switches. Trust comes only from the --trust CLI flag.
  - README: "shows the project decision, a way to change it, Use this project's setup everywhere, and every extension with its source, deciding layer"
  - Port: extensions/manager.agel only lists extensions with an On/Off toggle stored as a journal choice ('ext:' name). layers.agel/main.agel set *trusted* only from --trust. There are no decide or adoptProjectSetup actions.
- **small**: Extension rows can't be opened to show their tools, provides/needs/wants, actions, documents, events, secrets, prompt sections, hooks and folder. The deciding layer and source are also not shown.
  - README: "Clicking a row opens it in place ... its tools with their description's first line, contract summary, what it provides, needs and wants, actions"
  - Port: The manager.agel panel row is name + description + toggle. There is no details action.

## mcp

- **medium**: Streamable HTTP servers are only half supported. There is no initialize or tools/list, so `mcp` lists no tools for them and counts them as connected. The configured `headers` (e.g. Authorization) are never sent.
  - README: "**Streamable HTTP:** `url` and optional `headers`."
  - Port: extensions/mcp.agel:23 sets state 'http with tools nil and no handshake. mcp-call passes only fixed Content-Type/Accept headers to curl-argv. cfg "headers" is never read.
- **medium**: Several lifecycle and tool features are missing: - retry with 5 s→5 min backoff - reconnect when settings change - `status`/`reconnect` actions - status-chip popover with per-server details - `"disabled": true` - `cwd` - tools/list_changed refresh - `match` regex filtering - input schemas in listings - image results
  - README: "A failure or a dropped connection retries after 5 s, doubling up to 5 minutes."
  - Port: mcp.agel starts servers once on 'boot. An exited server stays 'exited. The status item is a plain span. The tool takes only (mcp) or (mcp server tool args). rg 'disabled|list_changed|match' in mcp.agel finds nothing.
- **small**: `${NAME}` is not replaced from Secrets in args/env/url/headers, and referenced names are not declared in the Secrets panel. Missing-secret errors with an Add button are absent too.
  - README: "`${NAME}` in `args`, `env`, `url` or `headers` is replaced by the secret `NAME`"
  - Port: rg -e '${' over *.agel finds no substitution. mcp-start passes env and args verbatim.

## messages

- **closed**: There is no `message` tool, so an agent cannot wake, steer or queue another conversation: a running or idle branch, a parent, a peer, or a concluded branch (which a message would resume). Branches report to their starter only once, not after each run. Cross-project `tell` between Ultimates and image forwarding are also missing. Now: `(message to text [steer])` in `forest.agel`: #id, id or @ultimate; refuses the user, itself, unknown standing names, the root and, from a subagent, anyone but its parent; steers a busy recipient or queues with steer #f, wakes an idle one, reopens a concluded one; a child or branch the sender started reports its next answer. Images are not forwarded yet.
  - README: "`message { to, text, steer?, images? }` returns the message id at once."
  - Port: The deftool list has no 'message' or 'tell' (forest.agel only has note, which does not wake; notify; conclude; resume, which reopens without sending). agents/ultimate.md tools list has no message. forest.agel:140 'watch caller b' is unwatched after the first report (forest.agel:213). A search for tell/remotes/'other project' finds nothing.

## models

- **small**: The model picker is a plain grouped <select> of model names. It has no search and no per-model context window, thinking support or price per million tokens.
  - README: "a searchable model picker grouped by provider (availability, login status, context window, thinking, price per million tokens)"
  - Port: extensions/models.agel model-select builds <select><optgroup> with (id label) rows. The labels come from defmodels lists (providers.agel prov-rows give the name only), even though catalog-data.agel holds prices and context sizes.
- **small**: Thinking levels are not clamped to what the model supports. The chip and Shift+Tab always offer the fixed low..max list. A conversation whose model the provider no longer lists does not get the '<provider>/<id> no longer exists. Pick a model.' message or the one-click '→ <model>' switch.
  - README: "The chip's thinking row offers the model's supported levels (Pi's `getSupportedThinkingLevels`), and Shift+Tab cycles them"
  - Port: models.agel: effort-levels is a constant (list "low" "medium" "high" "xhigh" "max"), and cycle-effort walks it for any model. rg -i 'no longer exists|clamp|supported.*level' over *.agel: none.

## notices

- **small**: Toasts have no levels (info 5 s, warn 9 s, error 15 s), no hover-to-keep, no dismiss button and no four-at-once cap. Server-originated notices are broadcast as toasts to every page instead of going to Activity.
  - README: "Info fades after 5 s, warnings after 9 s, errors after 15 s; hovering keeps them, and each can be dismissed."
  - Port: web/ui.js:72-76 toast() appends text and removes it after a fixed 5000 ms. extend.agel:160 toast! sends to every page in *pages*.

## onboarding

- **medium**: The setup tool and its inline setup cards are missing: an Extensions card (recommended Jev/Web search checkboxes, default-off extras, missing-secret Add buttons), a Project 'Use this project's setup?' card, and a Git card with Set up Git. There is no onboarding.choice flow either.
  - README: "The deferred model tool `setup { card: 'extensions' | 'project' | 'git' }` is offered only to agent definitions that name `setup`."
  - Port: rg found no deftool "setup" and no setup-card or onboarding.choice. skills/how-ultimate-works/SKILL.md step 1 only has the agent offer git init in chat. The extensions/project cards and applyFirstRun don't exist.
- **small**: There is no user setting to turn onboarding off, no 'project setup' / 'set up git' status-line reminders with help actions, and Walk me through Ultimate reruns full onboarding instead of only the walkthrough.
  - README: "A machine whose user knows Ultimate sets `"onboarding": false` in `~/.ultimate/settings.json`"
  - Port: server.agel:373-398 start-onboarding is used by both 'onboard' and the ⌘K 'Walk me through Ultimate' (web.agel:1034). rg found no "onboarding" setting lookup and no help { card } action.

## parallel

- **small**: web_fetch does not use Parallel's Extract API: no JavaScript-rendered pages, no PDFs, no array of up to 20 URLs, no objective. Search takes one query with no searchQueries or maxResults. The collapsed result cards (domains, n results or pages, Add key button) are missing.
  - README: "fetches clean page content with parallel.ai through `web_search` and `web_fetch`"
  - Port: extensions/web-tools.agel: fetch is plain curl plus tag stripping of one URL (40 KB). search posts a single objective with max_results 8 and returns plain text. No tool renderer for search/fetch in web.agel.

## pause

- **small**: When a subagent hits the rate limit, its mid-turn parent gets no 'pause.held' entry naming the child. There is also no note under the composer while paused ('Paused — your message runs on Play').
  - README: "the parent gets one `pause.held` entry naming the child ("#468 hit anthropic’s rate limit · Ultimate paused until Play")"
  - Port: extensions/pause.agel pause-for-limit! adds only the @ultimate 'pause' card. rg -i 'paused until Play|runs on Play' over *.agel: none (only the popover's explanatory line).

## plan

- **closed**: The plan tool has no epic/task ledger. The original has epics (E1) and tasks (E1.1), create/update/show, timestamped task notes, verdicts, dependencies, acceptance criteria validation, `met`, child-conversation linking and coordinator-only edits. Now `extensions/plan.agel`: create/add/update/note/show with the original's checks and error texts, ledgers per coordinator up the owner chain, children read-only.
  - README: "The `plan` tool creates epics (`E1`) and tasks (`E1.1`), updates them, adds timestamped task notes, and reads full plans with `show`."
  - Port: ext.agel:174 `(deftool "plan" ...)` only replaces the conversation's plan with a title and a flat list of (key task status) rows. rg found no hits for epic, acceptance, "met", verdict, notes or child linking in any *.agel file.
- **closed**: No plan.note listing open epics/tasks before a run's input; branches don't start with an empty plan; children can't read their coordinator's ledger; no task index that retitles child conversations. Now a plan note (a hidden note entry) lists open epics and tasks with deps and child ids when it changed, before the run; linking a child retitles it "E1.1 · title"; children read the coordinator's ledger. Not in: the empty plan for lineage branches (the port has no history forks).
  - README: "a `plan.note` entry (hidden in the transcript) lists non-done epics and their tasks, including dependencies and linked child conversation numbers"
  - Port: rg for plan.note, coordinator ledger or task-to-child index found nothing. The plan is a per-conversation field set by the 'plan record (ext.agel:172) and only rendered by plan-pill in web.agel.
- **partial**: The plan panel is reduced to a pill with a task list. Missing: the expanding card with epic bodies split into sections, an acceptance-criteria checklist with confirmed/estimated marks, task details (role, dependencies, linked child, notes, branch/landed state), copy-link, and per-epic criteria progress on landing cards and the sidebar. Now the pill shows the newest open epic (`E2 · 1/4 done`, `+N`, or criteria `3✓ 3/8`), a linked worker's task and `↑ #coordinator`, and the card shows body sections, the criteria checklist, tasks with role, deps, child link, verdict and notes, done epics folded. Not in: criteria estimates, copy-link, landing-card criteria counts, worktree state per task.
  - README: "the landing card shows it as `Criteria 6/8 confirmed · 2 estimated`"
  - Port: web.agel:510-520 plan-pill renders a <details> with 'title · n/m done' and rows of key/task/status only. There is no criteria progress document or landed-note criteria count.

## presence

- **closed** (medium): Presence shows only an anonymous count of other open pages, including your own other tabs. Missing: per-person faces with initials and colour, a tooltip naming their surface or conversation, faces on sidebar rows, idle fading, and grouping by Tailscale login. Now each page records its Tailscale login and name (event stream and GET /), and presence groups pages by person: a login other than the machine owner is its own person; this machine's browser and the owner's devices are one, named after this machine's user. The title bar shows a face per other person (initials on a hue of their own, up to four, then +n) whose tooltip names their conversation or surface, and the sidebar row of the conversation someone looks at shows their small face. A page reports `visibilitychange`; a person whose every page is hidden fades and reads idle; closing the last page removes them. You never see your own face. `tests/presence.sh` on both seeds. Not done: pages an agent drives are not told apart (the port has no agent-driven pages to mark).
  - README: "Each other person shows as a small face (initials on a colour of their own) in the title bar"
  - Port: extensions/presence.agel (6 lines) counts map-keys *pages* and draws identical dots. rg 'initials|visibilitychange|row-end' finds nothing.

## projects

- **medium**: There is no project rail: no swatch column with live waiting/working state, no hover stats (running, idle, questions, failures), no pin, no other machines from settings remotes, no tailnet links, no phone title-bar button. Only a plain ⌘K dialog lists the local instances.
  - README: "A project switcher at the window's left edge and in ⌘K: every Ultimate running on this machine and on your other machines"
  - Port: extensions/projects.agel (29 lines): a registry of instances/*.json and a 'Projects' dialog listing name, path and URL. A search for rail/remotes in web.agel and extensions finds nothing. swatch-style exists only for the sidebar header (web.agel:120).

## prompt

- **closed** (medium): Conversations get no per-conversation build note when the build differs from their last run. Such a note would name the landed branches ('landed: <title> (#N)'), 'Instructions changed' or 'Docs changed' for @ultimate's AGENTS.md, docs/*.md and agents/*.md, and show as a '↻ Reloaded · <branch> #N' divider linking to branches. The self toast 'Landed <branch>' is also missing. Now `extensions/build-note.agel` records each conversation's last build (the clone's commit, the generation, and for @ultimate cksums of the clone's AGENTS.md, docs/*.md and agents/*.md) as `build-seen` journal records; a new conversation records its first build silently and a child starts from its parent's. The input that starts a run gets `Build changed: a → b · generation N · landed: <title> (#N), <subject> · Instructions changed: … · Docs changed: …` when anything differs, landed branches found by the lander merge's `from #N` or the Ultimate-Conversation trailer (a commit made outside Ultimate is named by its subject). The transcript draws it as one divider (`↻ Reloaded · <branch> #N · … · +K more` with links, else `↻ Instructions changed`, else `↻ Reloaded · build a → b`), the full text on hover. `tests/build-note.sh` on both seeds. Not done: re-applying a standing agent's changed definition, and the self toast `Landed <branch>`.
  - README: "the input that starts a conversation's run gets a `prompt.build` note when the build differs from the one its last run started on"
  - Port: Only main.agel swap-done adds a fixed 'Build changed: the core restarted on its current source.' system entry, and only to the conversation that asked for the restart. rg 'landed:|Instructions changed|Docs changed|prompt.build|Reloaded ·': none.

## push

- **closed** (medium): Notifications have no inline Reply/Approve actions, are not closed on other devices when a question is answered (close(tag)), and tapping does not open the question or Inbox item. Now a question's push carries its conversation and call; the service worker shows **Reply** (a text action) and, when every question has a recommended option, **Approve**, both answering through `POST /api/push-answer` while the question is still open (409 otherwise; Reply's text answers a single question or is the note to several). Tapping opens the question's Inbox item. Answered questions' tags are listed in `/api/push-latest`'s `closed`; the service worker closes them on its next push and any open page closes them when it loads or becomes visible. `tests/push-actions.sh` on both seeds (the browser side is not driven by a test). Not done: a dedicated close push, so a phone with no other push and no open page keeps the answered notification until then.
  - README: "It has an inline **Reply** (Chrome's text action) and, when every question has a recommended answer ..., **Approve**"
  - Port: extensions/push.agel sw.js handles only push and notificationclick (navigates to path=/?conversation=c). There are no actions, no closed-tags document and no close. docs/ultimate-in-agel.md:268 says 'No inline Reply/Approve buttons.'
- **closed** (small): Landings do not push. Now every landing pushes "#N landed · title" with the lander's outcome, tagged landed-N and opening the branch (tests/push-landed.sh on both seeds); a failed landing still sends no push, and the on-screen rule still suppresses it like any push.
  - README: "**A landing** (`workspaces.landed`)."
  - Port: push.agel hooks only 'turn-end of @ultimate and 'commit for ask calls and @ultimate's model failures. It has no lander/landed hook.

## questions

- **small**: Card picks and notes aren't kept across reloads or devices. @ultimate can't settle a question for the user ('answered for you'). There is no partial 'Send N of M' or 'Send note', and no hold-to-send.
  - README: "What the user picked and typed on a card lives in durable UI state, by message (`ext.questions.cards`)"
  - Port: web/ui.js persists only the composer draft in localStorage. The card form state is DOM-only. rg found no 'answered for you', 'Send note' or settle action. The card's buttons are Dismiss, Undo and Send (web.agel:269-283) with a 3 s undo window.

## read-aloud

- **partial** (large): Read-aloud is only the browser voice reading the message's raw innerText. Missing: - OpenAI and Gemini voices - Speech settings (voice, speed) - listening rewrite via the summary model (drops code/paths/URLs) - sentence streaming while replying - spoken-text highlight and click-to-seek - playback bar (skip, pause, progress) - Media Session controls Now partial: extensions/read-aloud.agel has one page player keyed by message that splits the answer into sections (a short first one), strips it for listening as the original's plain strip does, and plays sentence by sentence with the system voice, OpenAI (gpt-4o-mini-tts, OPENAI_API_KEY) or Gemini (GEMINI_API_KEY), prefetching the next sentence through /api/speak (24 kHz PCM16 wrapped in WAV). The Speech settings (voice, OpenAI voice cedar, Gemini voice Charon, speed 1.1×; OpenAI by default when its key is set) open from the bar's speed. The playback bar above the composer shows Preparing/Reading/Paused/Failed, paragraph, sentence and time left, skips by paragraph and sentence, pause, stop, Resume after a failure and a progress line, and keeps playing across conversations; the sentence is highlighted with the CSS Custom Highlight API and a click in the message plays from there; Media Session gives lock-screen pause and stop; the speaker sits on agent answers only and turns into pause while playing (`tests/read-aloud.sh`). Not in: the summary-model rewrite (prepare) and its section cache, OpenAI Realtime voices, Gemini's parallel clause requests, the learned speed clock, speakSystem/speak contracts for other extensions.
  - README: "The playback bar ... Preparing, Reading, Speaking or Paused, then paragraph, sentence and time left"
  - Port: extensions/read-aloud.agel (13 lines): one button that speaks md.innerText at rate 1.05. rg 'gpt-realtime|gemini.*tts|mediaSession|highlights' finds nothing.

## recall

- **medium**: Recall shows nothing to the user: no band animation on the checked bubble and no memory chips under it that open the Memory surface. It is not stored as an entry at the message's position (it is re-added to the system prompt every request). It ignores the 20%-context threshold and the skip for recently recalled memories, and does not cover branch messages. The memory tool's query is substring matching, not classify-based search.
  - README: "Recalled memories fly in under the bubble as chips; a chip opens the Memory surface on that memory."
  - Port: extensions/recall.agel (21 lines): a defprompt adds a <recall> block to @ultimate's system prompt from word overlap with the last user entry. No UI, no entry, no state. forest.agel:236 memory tool does index-line text matching. The classify extension exists but recall does not use it.

## review

- **medium**: Review offers only uncommitted changes or a workspace branch. It has no commit (`<sha>`) or `<a>...<b>` landing-range specs, no typed spec, no recent commits/landings in the picker, no `?review=<spec>&file&line` deep links, no DiffsHub link, and no recipient taken from the commit trailer.
  - README: "`<sha>` (or any ref naming a commit): that commit against its first parent ... `<a>...<b>`: what `b` changed since it forked"
  - Port: diffs.agel:758-766 builds the spec only as 'uncommitted' or '<workspace base>...HEAD' for the viewed workspace conversation. rg for 'review=', 'diffshub' and rev-parse --verify finds nothing. diffs.agel:841 recipient is the picked target, else the workspace conversation, else @ultimate.

## screen-recorder

- **small**: While recording there's no badge with elapsed time, Cancel and Stop, no 30-minute auto-stop, and no Escape to discard. Screen audio and mic aren't mixed through an AudioContext into one track, so with two audio tracks only one is typically recorded. The button also shows on touch devices.
  - README: "every prompt box shows the badge (elapsed time, Cancel, Stop) and a red hairline ... Recordings stop themselves after 30 minutes."
  - Port: extensions/screen-recorder.agel toggles a class on the button and puts the screen tracks plus mic audio tracks into one MediaStream for MediaRecorder. There is no AudioContext, no timer/limit, no cancel path and no badge.

## secrets

- **closed** (medium): The Secrets panel lists only stored names with Delete and a free name/value form. Missing: - secrets that extensions declare (description, 'needed by', 'Get a key' link, missing state) - 'set · 5m ago' - name validation (^[A-Z][A-Z0-9_]*$) - Replace - delete confirmation - the setup status warning for missing declared secrets Separately, every secret is exported into every agent bash command, which the README's model does not do. Now extensions declare secrets with `defsecret` (classify, cloud, dictation, web, video, with the original's descriptions and key links), and the panel lists every declared secret of an enabled extension and every stored one: description, `needed by …` or `no enabled extension needs it`, Get a key, and `set · 5m ago` (from `secrets-meta.json`) or `missing`. Add or Replace opens an inline form; `+` adds a new name, upper-cased as you type and checked against `^[A-Z][A-Z0-9_]*$`; Delete asks first, with Cancel focused; while an enabled extension lacks a declared secret the status line warns with an Add button. `tests/secrets.sh` on both seeds. Still different: there is no show toggle on the value field; the form is a `<form>` with `autocomplete=one-time-code`, not a formless field; and every secret is still exported into agent bash commands.
  - README: "lists every secret an enabled extension declares and every stored one"
  - Port: extensions/secrets.agel: the panel maps map-keys of read-secrets. rg 'defsecret|needed by|A-Z0-9_' finds nothing. The bash wrapper (secrets.agel:28-33) exports all secrets.

## self

- **closed** (small): Missing: the 'core changed · restart' status item (and 'restart failed' with its reason), the toast naming changed sources after a new web bundle, and the automatic host restart after a landing that changed the core. Now `extensions/self.agel` has all of them: the core's files are compared every ten seconds and after each run, a rolled-back restart shows `restart failed` with the self-test's output, the first pages after a restart get a toast with the files that changed, and a landing into the clone the instance runs on says "Restarts the host" and does it (`tests/self.sh`). They need the supervisor (`ultimate-supervised`); without it the button says so.
  - README: "the status line shows `core changed · restart` just left of `live · gen N`; clicking it restarts the host"
  - Port: main.agel:74 restart tool only commits 'swap. A search for 'core changed'/'restart failed'/api/restart finds nothing. No defstatus for core change. lander.agel never commits 'swap; only update.agel does.

## setup

- **medium**: The setup check covers only installed binaries (git, git repo, claude, curl, rg). It lacks the areas Login, Summary model, Agent models, Agent definitions, Providers, Secrets, Extensions, Project setup, Cloud backup, Worktree setup and Project memory, the fix buttons, and the hidden setup.note to @ultimate.
  - README: "Its popover lists every area with what is set up, what is missing, what the user loses and a fix button"
  - Port: extensions/setup.agel (whole file) has five binary/repo checks and a 'Check again' dialog. rg for setup.note finds only a durable.agel comment. *agent-errors* is never surfaced.

## share

- **small**: The share target accepts no files and doesn't open the composer with the shared content unsent. Shared text is sent straight to @ultimate as a message.
  - README: "what you share opens @ultimate with it in the composer, unsent ... files attached as a drop would attach them"
  - Port: extensions/share.agel: manifest share_target is method GET with title/text/url params only. The /share route calls (input *standing* "[shared]\n...") and redirects. There is no multipart/files and no service-worker stash.

## shortcuts

- **small**: The shortcuts editor is a plain text-input dialog with Reset all. Missing: - key recording - per-row Turn off/Reset - search and filters (bound/all/changed/problems) - grouping by extension - conflict and browser-reserved-key 'problems' - the read-only 'other keys' list - reading the `shortcuts` map from settings.json, with live apply (it needs a page reload)
  - README: "**Problems:** keys two commands share when one of them was changed (only one of them runs), keys the browser keeps"
  - Port: extensions/shortcuts.agel stores overrides as a choice, not settings.json "shortcuts". The dialog renders <input> per command. Save toasts 'reload the page'. No conflict detection.

## side-chat

- **closed** (large): The general side chat is reduced. It runs on the full 'ultimate' agent (so it can edit files) rather than a read-only side-chat definition with its own prompt and family. It never catches up on the source's later activity, and it has no 'caught up' lines. Now extensions/side-chat.agel runs the fork on agents/side-chat.md (the original's prompt; read, memory, search, fetch, bash, codemode, ui, side_chat_handoff; no edit or write), starts it from the source's last exchange and folds a "caught up" digest of the source's later entries into each turn (`tests/side-chat.sh`).
  - README: "It can read and do quick checks, but cannot edit files."
  - Port: ext.agel:279 creates the side chat with (new-conv 'side "ultimate" ...) and seeds it once with the last 20,000 characters of the transcript. agents/ has only side-question.md (Talk it through), no side-chat.md. rg 'caught up' found nothing.
- **closed** (large): There is no side_chat_handoff tool for sending a brief to the source, a branch on screen or another standing agent by @name. The fork has no end: no X to end it, no ending after 20 quiet minutes, no summary card back to the source, and no new fork carrying the summary forward. Now `side_chat_handoff` sends a brief to the source, a branch (#N) or a standing agent (@name), with `#t` ending the chat after that turn; the X ends it now and 20 quiet minutes end it; a summary turn writes what was decided or left open as a note to the source without waking it; the next turn starts a new fork with that summary (`tests/side-chat.sh`). The window still lives in the right panel: no dock, pop out or floating window.
  - README: "`side_chat_handoff` sends a brief to the source, to a branch on screen, or to another standing agent by `@name`"
  - Port: rg 'side_chat_handoff|handoff' in extensions/talk.agel and ext.agel: none. The only path back is the side-send-back! button, which posts the last answer as a note (ext.agel:291). No inactivity timer and no end or summary logic.
- **partial** (medium): The side chat has no voice. There is no mic or Talk shortcut sending speech to the fork, replies are not read aloud by default, and there is no transcription through OPENAI_API_KEY or audio for Gemini. The window cannot float, dock or pop out, and there is no Ctrl/Cmd+Shift+V toggle. Now the side chat has a mic (dictation's recorder with a sink) that sends the transcript as a spoken turn ("[spoken] ...", shown with 🎙), and the Talk shortcut talks to it when the composer is switched to Side chat or its window is focused; replies are spoken as written by default through read-aloud's player and Speech setting, highlighted in the reply, with a Speak replies switch, and a new turn interrupts them. The window docks in the panel on the agent surface and floats elsewhere, Pop out and Dock move it, Side chat: open or hide (Ctrl/⌘+Shift+V) tucks it away without ending it, and on a phone it is a bottom sheet (`tests/side-chat.sh`). Not in: the 1280 px auto-dock rule (floating is chosen, or other surfaces), Gemini receiving the recording itself, playback held while recording, pasted screenshots in the window.
  - README: "Side chat is a temporary fork you can type or talk to... Replies are read aloud by default."
  - Port: Side chat is a plain text form in the right-panel 'side' tab (web.agel render-plain-side). dictation.agel and read-aloud.agel only cover the main composer and a per-message speaker button; neither mentions side chat. No mod+shift+v key.

## sidebar

- **closed** (medium): Rows have no row menu: no Rename (inline or double-click), Conclude/Resume with the pending-work dialog, Review changes, Workspace details or per-row Compact context. The user cannot conclude, resume or rename from the UI. Now each branch row has the original's … menu (`extensions/row-menu.agel`): Workspace details (the Info panel), Review changes, Rename (inline or on double-click; Enter or blur saves, Escape cancels), Compact context (disabled while it works) and Conclude or Resume. Conclude checks the subtree's checkouts: uncommitted files or unlanded commits open a dialog naming them, and the checkout is kept; otherwise clean, landed checkouts are removed. Concluding the branch on screen goes back to @ultimate. Live sidebar patches keep the menu open and a rename being typed (`Ultimate.beforePatch`). Checked in `tests/row-menu.sh` on both seeds and in the browser.
  - README: "A row's `…` menu offers Workspace details (opens Info), Review changes, Rename ..., Compact context ... and Conclude or Resume."
  - Port: web.agel side-row/side-item (138-156) render only a link. rg for rename/Workspace details/Review changes finds nothing. There is no conclude/resume/rename defaction or /api route: conclude and resume exist only as agent tools in forest.agel:250-253.
- **closed** (medium): In-flight rows are much reduced. Subagents are not nested under their parent (ChildRow / Sub-agents group), worktree branches show no `N commits` / `+ N edits` counts linking to Review, and there is no unread mark (seen tracking). Now subagents sit under the branch that started them at any depth (mark, role, `#id`, state); a branch with a checkout shows `N commits` not yet on its target and `+ N edits`, each opening Review, read again only when the journal moves; and a row with entries since the person last had it on screen carries an unread dot (seen counts kept per conversation when a page navigates). `tests/row-menu.sh` on both seeds; checked in the browser.
  - README: "A branch with a worktree also shows `N commits` not yet on its target and `+ N edits`, each opening Review"
  - Port: web.agel:131 branches() returns kind 'branch only. In flight (188) maps side-item over the branches, so subagent conversations never appear in the sidebar. rg for 'seen', 'commits' or 'edits' in the sidebar code finds nothing.
- **small**: The Landed section is not grouped by feature (tag, ×N, summed commits), does not open the range in Review, and has no `+N more`. There is no Earlier section, and the hover summary history is missing (only a title attribute with the current summary).
  - README: "one row per feature: its tag, `×N`, the commits summed and the age. The count opens the range in Review"
  - Port: web.agel:196-198 lists take-last 20 landed subs with a 7-character tip, linking to the conversation. Sections are only In flight, Active automations, Landed and Concluded. web.agel:148 sets attr title to the current summary; there is no summaries history action.

## sounds

- **closed** (large): The opt-in 'sound of agents' (project activity played as music in chiptune, orchestra or crazy variants, with a demo) is missing. Now extensions/sounds.agel broadcasts happenings (a conversation starts or stops, each tool call by role and kind, a git commit, a landing, a failed landing or run) and the page plays them in Chiptune (150 bpm: pulse, triangle and noise), Orchestra (96 bpm: an instrument per role) or Crazy (128 bpm: snare, acid riff, hats, zaps, a bitcrusher that bites harder per call), in D major over I-vi-IV-V, quantized to sixteenths with 3 happenings per step and a motif per role; idle is silence; hidden, offline or just-back tabs take happenings as heard; Landed plays the kalimba once. 'Play the sound of agents demo' and Start demo play about 40 s of a scripted feature (`tests/sounds.sh`; the engine is WebAudio rather than Tone.js, checked in the browser for errors, not by ear).
  - README: "an opt-in **sound of agents** that plays the whole project's activity as music"
  - Port: There is no agents-music code in sounds.agel or web/*.js, and no 'Play the sound of agents demo' command.
- **closed** (medium): The opt-in narrator (spoken lines per notification through read-aloud's voice, the browser voice or a local TTS command) is missing. Now the narrator (off by default) gathers cues for 1.5 s and speaks one line per kind, questions first, with the original's wording, counts and eight-word titles, Announce new branches for Started; it speaks with read-aloud's OpenAI or Gemini voice, a local command ("sounds": {"voice": "local", "command": [...]}, line on stdin, 24 kHz mono PCM16 raw or WAV out, checked; 60 s budget, 20 s deadline), or the browser voice as the fallback, never OpenAI; "voice": "off" keeps it in the browser; the last 50 lines are cached (`tests/sounds.sh`). Not in: keeping unsaid lines across a bundle reload.
  - README: "an opt-in **narrator** that says what each one is about"
  - Port: extensions/sounds.agel (26 lines) only plays oscillator tones for answer, question and landed. rg for narrator, speechSynthesis in sounds, or sounds.command found nothing.
- **closed** (small): No 'Failed' notification sound. No status-bar popover with a volume slider and per-notification checkboxes and play buttons. Only a global mute command exists. Now Failed sounds when @ultimate's run errors, Finished only for its answer to typed input, each event once per browser (Web Lock plus local storage claim), and the status bar's 'sounds' opens a popover with the switch, a volume slider, a checkbox and play button per notification, the narrator, Announce new branches, the sound of agents with its variants and Start demo (`tests/sounds.sh`).
  - README: "a volume slider, the narrator, the sound of agents with its variants and demo, and a checkbox and a play button for each notification"
  - Port: sounds.agel handles 'answer', 'question' and 'landed'; its only control is the 'Sounds: mute or unmute' command (choice sounds-muted). It has no failed cue and no volume.

## splash

- **small**: There is no boot screen: no wordmark with loading rows, no prompt that takes typing before the app is ready and moves it into the composer, and no 'still loading/failed' notice after 8 s.
  - README: "a prompt line you can type into before the app is ready"
  - Port: The port doc marks splash 'not needed' (server answers in 70 ms). No splash code exists. rg 'Loading Ultimate' finds nothing.

## status

- **closed** (medium): The status summary is missing most of the original's fields: head (sha, branch, behind, ahead, fetchedAt), generation, watchdog failures since 'since', provider health states, questions.first, waiting (Inbox count including the dream ask), busy and idle counted by lineage, the extensions list with enabled/error, and the optional projectProgress hook. Now `GET /api/status?since=ms` answers `at`, `generation` (the supervisor passes `--generation`, bumped on each swap), `head` (sha, branch, behind, ahead, fetchedAt; absent without update or a git clone), `failures` since `since` (default 24 h) with titles, `providers` from health with state and a failing one's cause and error, `questions` (count and the oldest's text, conversation, message), `waiting` (the Inbox count, dream ask included), `busy` (branches and standing agents running themselves or through anything they own, each once) and `idle` (open branches at rest), `extensions` (name, source, enabled, load error), and `progress` from a project's `defprogress`. `tests/health.sh` and `tests/web-swap.sh` on both seeds; `progress` is not covered by a test, and every extension reports source `builtin` (the port does not track user or project sources here).
  - README: "the clone's commit, failed runs, provider health, open questions to the user, how many branches and standing agents are busy"
  - Port: extensions/status.agel returns project, url, host, model, provider, working (count of busy conversations), inbox count, landing, paused, goal, records and cost. No since parameter, no head/failures/providers/extensions/progress. rg 'projectProgress': none.

## status-line

- **small**: The composer status line lacks the git branch, the 70%/90% warning and error colours on the context meter, and the hover breakdown per model and tool. Stored messages have no hover details (context share of the window, cost, turn duration and turn cost).
  - README: "Hovering a stored message shows its context and cost on its action row (`messageDetails`)"
  - Port: web.agel:484-494 render-status-line shows cwd, ↑↓RW, CH%, cost with an always-on '(sub)', and a plain context bar with no thresholds or tooltip. A search for git branch/abbrev-ref/messageDetails/text-warning in web.agel finds nothing.

## subagents

- **closed**: The subagent tool only does a foreground start (agent, task). It has no background start, message/steer, wait, list, stop, land or discard operations. Now background, message, wait, list and stop are in `forest.agel` (`tests/messages.sh`); land and discard came with isolates (`tests/isolate.sh`).
  - README: "`message {id, text, steer?, images?}` steers a busy child ... `wait {id}` returns the latest answer; `list` shows your children."
  - Port: forest.agel:243-246 deftool "subagent" takes (agent task) or a list of agents. subagent/subagents (forest.agel:150-186) create the child and poll until it answers. No message/wait/list/stop/land/discard ops; rg for steer/background/land in the subagent tool found nothing. claude-native.agel:38 schema has only agent and task.
- **closed** (medium): No history forks (fork: true), no image forwarding, and no agents made on the fly (label, family/model, thinking, tools, instructions without a definition). Now `(subagent start key value ...)` makes an agent from the call, with the original's base instructions, tools from the parent's and never `subagent`, a worktree when it may write, and a family or model that must have a login; the overrides also apply over a named agent; `fork #t` gives the child the parent's history up to the call; a `subagent-run` record keeps what each start runs on, and the sidebar marks agents made on the fly (`tests/subagents.sh`). A fork carries the history as one entry, so it does not share the parent's prompt cache. Image forwarding is a separate line of work.
  - README: "`start {label, task, family? | model?, thinking?, tools?, instructions?, isolate?}` without `agent` makes a child from the call"
  - Port: The subagent tool in forest.agel refuses names not in *agents* ('no agent definition named'). It takes no fork, images, label, family, model or instructions argument, and there is no subagents.runs record.
- **closed**: Subagent isolates are not implemented. A child always runs in the parent's directory, so `isolate: worktree` (the shipped worker's) does nothing. Now a definition with `isolate: worktree` gets a checkout from its parent's HEAD (`open-isolate` in `forest.agel`), with the worktree setup commands; `subagent land` fast-forwards the parent, refusing dirty, busy, moved or lander-guarded targets; `subagent discard` removes a clean checkout and keeps the branch; `stop` lists uncommitted paths; the shipped worker is the original's, isolated (`tests/isolate.sh`).
  - README: "`"worktree"` (the shipped worker's) gets a checkout made from the parent's committed HEAD"
  - Port: forest.agel:155,174 new-conv for a subagent always passes (conv-cwd caller). The `isolate` field is parsed in layers.agel:66 but nothing reads it. Only branches get open-workspace (forest.agel:139). agents/worker.md has no isolate field.
- **closed** (medium): Several definition fields are parsed but ignored. `resident: true` does not create standing agents (only @ultimate exists), and `skills`, `summaries: false`, `chapters`, `title`, `icon` and `tint` have no effect. Now a resident definition is a standing agent with its row under Agents, its title, icon and tint, `@name` as its address and an ordinary row once its file is gone; `skills` limits the prompt's list; `summaries` works; definitions are read again on every start (`tests/definitions.sh`, `tests/summaries.sh`). An icon outside the port's set of about fifty shows the initial. `chapters` is accepted and ignored: the original dropped it.
  - README: "`resident: true` makes it a standing agent. ... `skills`: a YAML list of the skill names its system prompt lists"
  - Port: layers.agel:65-66 lists these fields in agent-fields, but rg for "resident", "skills", "summaries", "chapters", "tint" or "icon" lookups on a definition finds no reader. forest.agel:26 creates the one standing conversation, @ultimate, hard-coded. model.agel:72-74 lists every skill for every agent.
- **closed** (medium): The Agents tab is a read-only list. It has no config view to edit, create, duplicate or delete definitions (saveDefinition/deleteDefinition), no grouping by family, and no list of invalid files with their errors. Now it groups definitions by family with each family's model and thinking edited in place, moves one to another family, lists those that pin a model and the files that do not parse, and opens a config view that saves a whole file or an overlay of what differs, refuses what an overlay cannot say, duplicates and deletes; built-ins are never written (`tests/definitions.sh`). Duplicate and the form's fields were not checked in a browser.
  - README: "Clicking one, or New, opens its config view ... Save validates as discovery reads and writes nothing when that fails."
  - Port: web.agel:985-989 render-agents prints each definition's name, tool count and description only. *agent-errors* (layers.agel:95-101) is collected but never rendered. There are no save/delete definition actions in the defaction list.
- **closed** (small): The shipped `designer` and `watcher` definitions are missing (the lander is code, not an agent definition). Now ultimate/agents/ has designer.md (the original's prompt, design family, worktree, no instance) beside watcher.md, plus dream-pass.md, and ultimate.md and coordinator.md carry the original's full prompts adapted to the port's tools and call syntax (sizing, assessments with Decisions blocks, delegation briefs, reviews, @ultimate's weigh-in, hands-off goals); checked by the full suites on both seeds.
  - README: "`worker` (fast family, worktree), `designer` (design family, worktree), `reviewer`, `lander` and `watcher`"
  - Port: ultimate/agents/ has coordinator, reviewer, scout, showme, showme-brief, side-question, ultimate and worker. No designer.md or watcher.md.

## system

- **medium**: The Agent Lanes timeline is flat. Missing: parent/child lane hierarchy, spawn lines, message links between lanes, call ticks (failed ones red), and blocks that open their calls and trace tree. The event stream has no per-row trace tree, no conversation filter and no paging past the newest 300.
  - README: "Lanes form a tree: children indented under the lane that started them, with a dotted guide"
  - Port: In web.agel:797-820, render-timeline always emits data-depth="0" and run spans only, with no calls or links. render-agent-activity takes the newest 300 events. There is no tree/trace view.
- **small**: Agents can't read the stream through an action (stream/lanes/tree with filters and cursors), and the polls counter is missing.
  - README: "agents can call it with `tools.action({extension: 'system', action: 'stream', args: …})`"
  - Port: There is no stream/lanes/tree action in server.agel or the extensions. The System surface is server-rendered HTML only (web.agel render-agent-activity).

## tailscale

- **closed** (medium): There is no Tailscale login allowlist (`tailscale.allow`, default the machine owner). Once served, the tailnet host name is simply admitted, so any tailnet user or shared device can use Ultimate. Fetch-metadata/Origin checks for tailnet requests are also missing. Now a forwarded request (X-Forwarded-*/Forwarded) or one naming a non-loopback host is never local: `http.agel` hands it to the tailscale extension, which admits it only while serving, for the served host and port, with an Origin equal to the served URL when present, a `Sec-Fetch-Site` of same-origin or none (same-site and cross-site only for a GET navigation to `/` as a document, without Upgrade), and a `Tailscale-User-Login` in `tailscale.allow` from the user directory's settings.json, or else the machine owner from `tailscale status --json` (re-read while it is missing). Stopping revokes at once. `tests/tailscale.sh` against a fake CLI on both seeds. Not done: a loopback request that carries identity headers without forwarding headers is still treated as local.
  - README: "admitting only explicitly allowed Tailscale logins"
  - Port: tailscale.agel adds the DNS name to *extra-hosts*. http.agel admitted? checks only host/origin against loopback plus extra hosts. rg '"allow"|tailscale-user-login' shows the login header is used only for sender labels (extend.agel:466).
- **partial** (medium): The port does not manage its own Serve mappings: it serves on the default HTTPS port and stops with `tailscale serve reset`, which wipes foreign mappings. Missing: - stable per-project ports (tailscale.json registry, ownership tokens) - tailnet addresses for previews - the status popover (QR code, copy/open, the allowed logins, problem states and hints with Check again) Now each project keeps a stable HTTPS port in the user directory's tailscale.json (`{"ports": {"<project>": {"port", "owner": "pid:token"}}}`, from 4747, skipping other projects' ports, never 443), serves with `tailscale serve --bg --https=<port>`, and stops with `tailscale serve --https=<port> off`, keeping the port and dropping the owner, so foreign mappings and Funnel are untouched. The status item opens a popover: the URL with Copy and Open, who may open it, tailnet only; or the problem state (not-installed, not-running, not-operator, https-disabled, port-conflict, error) with its hint, the hint's command as a copy chip, and Check again. `GET /api/tailscale-status` answers state, url, allow, owner, hint. Missing: the QR code, a lock around the registry, recovery of dead owners' mappings, and tailnet addresses for previews.
  - README: "Foreign targets, extra path handlers, and Funnel mappings are never modified."
  - Port: tailscale.agel: ts-start runs `tailscale serve --bg <port>` and ts-stop runs `tailscale serve reset`. The status item is a link only. No state machine, no tailscale.json, no QR.

## tasks

- **medium**: The Tasks tab lacks the meaning-based groups: Messages (Delivering to, Waiting on, Delivered), Landing, Scheduled (automations and retries with wake times), the Background fold, and Recent (the last 20 finished calls with durations and ×N folding). Rows have no raw-kind hover, and the composer has no open-messages count.
  - README: "grouped by what the work means rather than who owns it"
  - Port: extensions/tasks.agel (23 lines) lists only in-flight conversations with the current op and each conversation's plan. A search for Delivering/'Waiting on'/recent calls finds nothing. The landing queue shows only as a 'N landing' status chip (web.agel:1020).

## tester

- **closed** (large): The test tool does not refuse non-test commands. It has no wait option, its runs do not survive a restart, and it writes no log file under <home>/tester/. Results do not pick out failing test lines (up to 20), and there is no 10-minute idle timeout (tester.idleTimeout). Now extensions/tester.agel refuses non-test and compound commands with what to do instead, keeps runs in the journal with a log at <home>/tester/run-N.log, reruns unfinished runs after a web restart, delivers the result once per waiting conversation (steering a busy one) with up to 20 failing lines, supports (test cmd #t) waiting until the end or a steer, and stops a run silent for tester.idleTimeout (600 s) (`tests/tester.sh`).
  - README: "A restart reruns the command; each waiting conversation still gets the result exactly once."
  - Port: extensions/tester.agel (21 lines): one deftool "test" that start-jobs any /bin/sh -c command and keeps runs in an in-memory *test-runs* dict. The result is the tail of the output (6000 characters) and the exit code. No 'wait', no log path, no idle timeout. rg 'idleTimeout|tester\.': none.
- **partial** (medium): Identical requests are not joined. Passing results are not reused by working-tree snapshot, command and Node version (no tester.cache, no tester.select affected-tests reuse). bash does not refuse test commands without testReason, and there is no overrides log or action. Now identical requests join the running one, passes are reused by working-tree snapshot, command and Node version (and only cached when the tree did not change during the run), and bash refuses test commands without a "testReason: ..." argument, keeping each override (last 200) (`tests/tester.sh`). Not in: tester.select affected-test reuse, the overrides action.
  - README: "The tester wraps `bash`: a command that runs tests is refused unless the call passes `testReason`."
  - Port: rg -i 'testReason|tester.select|tester.cache|overrides' over *.agel: no hits. tester.agel has no cache, no key and no bash wrapper.

## todos

- **small**: @ultimate isn't told when the open to-do list changes: no todos.note before its next run. The todo tool lacks 'update' and an 'owner' argument, isn't restricted to @ultimate, and has no 300-character limit or keep-50-done retention.
  - README: "Whenever the open list changed since @ultimate last heard it, the input that starts its next run goes in after a `todos.note` entry"
  - Port: ext.agel:159-168 todo supports add/done/list only, owner = calling conversation. It is deftool #f with no grant. rg for todos.note or similar injection found nothing; (todos) is only read by the tool, the panel and dream.
- **small**: The To-dos panel has no 'Inbox · N' row for waiting questions, and done to-dos aren't folded away.
  - README: "one amber `Inbox · N` row while questions wait on the user ... and the done ones folded away"
  - Port: web.agel:928-938 render-todos shows an add field, 'Yours' and '@ultimate's' lists with done items inline. The Inbox · N row exists only in the sidebar (web.agel:180).

## update

- **medium**: Missing: the update popover (clone path, summary-model notes, newest commits, layers touched and what each needs), the quiet '✓ up to date' item with Check now, refusals for a dirty, off-branch, diverged or landing clone, 'Update with @ultimate' merge for a diverged clone, a lock shared across the clone with the FETCH_HEAD hourly fetch gate, 'install owed' and 'updated · restart' states, and update.applied/refused events.
  - README: "It refuses, and changes nothing, when: the clone has uncommitted changes to tracked files; it is on another branch or detached"
  - Port: extensions/update.agel (23 lines): an hourly 'git fetch; rev-list --count' and a '↓ N new · update' chip that runs 'git pull --ff-only' and swaps the core, toasting any git error. No popover, summary, refusal checks, merge flow, lock or events.

## video

- **medium**: Large videos have no Gemini Files API upload (resumable upload, ACTIVE polling, re-upload on expiry) and no ffprobe/ffmpeg preparation into 720p, 5 fps parts of at most 45 min or 100 MiB. Split videos are not asked part by part with time-labelled answers. Local files are sent inline as base64 in one request.
  - README: "Each prepared part is uploaded to the Gemini Files API once, on its first question: a resumable upload, then polling until the file is `ACTIVE`."
  - Port: extensions/video.agel (30 lines) base64-encodes the local file into inline_data in one generateContent body (the comment says 'under 20 MB'), or passes a URL as file_uri. rg 'ffmpeg|ffprobe|upload/v1beta/files': none.
- **medium**: video_ask has no from/to time range, fps, detail or thinking options and no usage line. There are no follow-up threads that replay earlier Q&A for implicit caching, no thumbnail, no stored video registry (video.videos), and no 30-day cleanup.
  - README: "`from` and `to` select a time range; `fps` changes sampling and `detail` is `low` or `high`."
  - Port: deftool "video" takes only (url-or-path question). The model comes from the videoModel setting, default gemini-2.5-flash. No thread state, usage or option parsing in video.agel.

## watchdog

- **closed**: No automatic continuation of runs that failed on temporary provider errors or stalled streams (retries after 1, 5, 15 and 30 minutes, sleep/wake awareness, repeated-stall detection). The original reports only after the retries run out. Now `extensions/watchdog.agel`: temporary errors (5xx, overloaded, timeouts, dropped connections, stalls, incomplete answers) get the four continuations from the same history, durable in the journal (`watchdog-retry`); a continuation due during or within 60 s of a host sleep waits; a busy or since-run conversation is left alone; stop cancels it. Not in: the repeated-stall shortcut.
  - README: "get up to four continuations, after 1, 5, 15 and 30 minutes (`RETRY_DELAYS_MS`)"
  - Port: extensions/watchdog.agel (22 lines) only posts a note to the owner when a system entry starts with 'The model failed'. loop.agel:97-103 model-failed ends the run with 'Send a message to try again.' rg for retry/continuation found only the pause extension (rate limits) and lander retries.
- **closed**: Failure reports carry no login hint, no last tool step and no structured failure card. @ultimate's own failures are never reported (no standing-failure card). The last 20 reported failures are not kept for status. Now reports carry the login or expired-credential hint and the last tool step, wake their recipient, @ultimate's own failure is a note in its transcript, and the last 20 are in `/api/status` as `failures`.
  - README: "Persistent and non-temporary errors become a `watchdog.failure` card with the conversation, title, error, last tool step and any login hint."
  - Port: watchdog.agel:10 skips c = *standing* and writes a plain note '#c (title) stopped: <first line>'. There is no login-hint diagnosis, no reported-failures list, and extensions/status.agel has no failure listing.

## workspaces

- **closed** (medium): Checkouts are never released or swept. No worktree is removed after a branch concludes, no startup sweep handles orphaned worktrees, and no `discard` exists. Worktrees accumulate in <home>/worktrees. Now a concluded branch's clean, landed checkouts are removed; at boot, checkouts under <home>/worktrees whose conversation is gone or concluded are removed when clean and landed (then `git worktree prune`), and `(subagent discard id)` removes a clean one. `tests/row-menu.sh` sweeps an orphan and keeps one with work.
  - README: "On open, a background pass releases concluded conversations' checkouts, then `sweep` removes clean checkouts"
  - Port: lander.agel only runs `git worktree add` (lines 29, 128). rg 'worktree remove|prune|release|sweep' finds none for workspaces.
- **closed** (medium): Several lander and isolation details are missing: - custom worktree `path`/`add`/`remove` templates - fetching and merging the remote branch before landing, and re-integrating once after a push rejection - the 2-minute no-output check watchdog - the `isolation`/`setupGit` flow for non-git or empty projects - `progress`/`pending` uncommitted and unlanded counts for sidebar rows and the conclude warning. Now all are in `lander.agel`: the three templates, also for the lander's own checkout; the remote merged first when it is ahead and once more after a rejected push; a check stopped after two silent minutes with its failed test lines; an isolated branch refused with the reason when the project has no Git or commit; a removed checkout made again when its conversation gets input; the landed branch's checkout freed (`tests/lander.sh`); the counts and the warning were already there (`tests/row-menu.sh`). The Setup dialog's "Set up Git in this empty folder" has no test. Checks still run inside the server's loop, so the page waits while they run.
  - README: "With `lander.push` it fetches the remote branch and merges it when ahead."
  - Port: lander.agel reads only isolates.worktree.setup. push-target pushes without a prior fetch and just reports a rejection. check-ms gives a total timeout only. rg 'uncommitted|unlanded|setupGit' finds no sidebar counts.
- **closed** (small): The lander has no stale-reference warnings (links/paths in AGENTS.md, agents/, skills/, READMEs, with .ultimate/refs-ignore). Now `extensions/stale-refs.agel` finds them by the original's rules and a landing's report lists those in files it changed or pointing at paths it changed (`tests/lander.sh`; the ignore file has no test).
  - README: "Every landing, in every project, warns about paths that no longer exist in the agents, skills and READMEs"
  - Port: rg 'stale|refs-ignore' finds only limits.agel's unrelated staleness.

## v2: agents, lander, codemode

What the original changed up to `a67c6034` (v2026.12) in messages, lineage and memory, workspaces and the lander, subagents, agents and skills, codemode, conversations, coding-tools and self. The port keeps what it had where the original only removed something.

- **closed** (large): One `message` tool. `(message to text wake #f)` leaves a note, `steer` and `wake` go by name, the result names the recipient's title, what a child or branch sends up is a note unless `wake #t`, and `to "project:<name>"` sends @ultimate's one-way message to another running project's @ultimate, delivered once per key (`tests/handoff.sh`, between two instances on this machine; not tried over the tailnet). `note` and `notify` still work.
- **closed** (medium): `conversations.answered` as an automation event that needs `where "conversation=12"`, with `once #t` waking one time and the answer in the wake (`tests/handoff.sh`).
- **closed** (large): A branch starts from its handoff alone, drawn as a folded Handoff card with who started it, the system prompt's size, the memories it can read, the brief and the context at start (`tests/handoff.sh`). Settings `branchBrief` puts the memory index back in front. The golden transcript of `tests/scenario.sh` changed because of this.
- **closed** (medium): A branch's answer to a person typing in it reaches its starter as a note and wakes nobody (`tests/handoff.sh`). It is told from other input by the sender line, so with the `sender` extension off such answers still wake.
- **partial** (small): A dismissed card opens again under "answer it after all", and the late answer reaches the asker as an input that names the question (`tests/handoff.sh`). Each sent answer still shows as one text, not beside its question.
- **closed** (small): Every agent is told to put what the reader needs in the card, message or final answer.
- **partial** (large): No roots, tally or abstracts. Memory is project-wide in the tools and @ultimate compacts itself, but the port keeps root #1 with its tally, the History page, the Memory surface and the branch abstracts: removing them is the owner's decision.
- **closed** (medium): `(compact)` summarizes the caller's own context before its next turn and wakes it with a reminder to read the memory and its open loops; @ultimate's and a branch's summaries have their own focus (`tests/handoff.sh`).
- **not done** (medium): "Go back to here", the catch-up note and the fold are gone in the original; the port keeps them.
- **closed** (small): @ultimate's prompt has "Setup is yours": the first task reads the project, writes a `project-overview` memory and the checks. The onboarding walkthrough stays.
- **closed** (medium): A failing lander check is not run again (`tests/lander.sh`).
- **closed** (medium): Lander checks reuse the tester's pass for the same tree, command and Node version when its snapshot descends from the landing's base, and record their own (`tests/lander.sh`). A line that waits for a whole test run still counts toward the time limit.
- **closed** (medium): The landing lock: `BEGIN EXCLUSIVE` on `ultimate-landing.lock.db` in the Git common directory around each comparison and fast-forward, `subagent land` included, two minutes' wait, the holder's pid beside it (`tests/lander.sh`, with another program holding it). It is held by a `sqlite3` process; without that program a landing goes on unlocked with a notice.
- **closed** (medium): A landing that changed the core restarts the host with the `update` extension on or off (`tests/self.sh`). The port has no packages to install.
- **closed** (small): A copied home never removes the checkouts of the home it came from: only checkouts under its own home, or named with its hash, are released. Not covered by a test.
- **closed** (small): `tools` in a definition was already not bounded by the parent's.
- **closed** (small): A `subagent` call shows each child's live work, then one line that opens to its report: agent, id, outcome, model, time, cost and its first words. Not checked in a browser.
- **partial** (medium): Review is optional and alone in the coordinator's prompt, and findings carry `Reach:`. The reviewer still leads a `reviewer-*` team when a project defines one.
- **partial** (medium): The coordinator's prompt proves a finding with a `tester` agent when one is defined. The agent itself belongs to ShowMe's area.
- **partial** (small): @ultimate's prompt covers the handoff, notes from direct chat, restarts after landings, codemode evidence, the self-improvement pass and other projects. Threads are left to the threads extension, and `goal` and `plan` stay as they were.
- **partial** (small): The `self-improve` skill is new. `how-ultimate-works`, `integrate-ultimate`, `adopt-ultimate-setup` and the chapter steps in `archive` stay, since the port still has what they describe.
- **partial** (medium): Scripts call actions with `(action name (dict ...))` (`tests/introspect.sh`). Secrets, logins, extension switches, permission cards and the user's own answers are refused, where the original now allows everything. `tools.setDoc` and `tools.sql` are not in: the port's state is its journal, which has no SQL.
- **partial** (small): `conversations-of` takes `after` and `limit`; `system`, `doc` and `agents` read other projects. `entries` gives no cost.
- **closed** (small): Titles and summaries refresh at the intent and at each reply only, and a reply is told to keep the title verbatim unless the subject changed (`tests/summaries.sh`). Settings `summaryOnSteer` keeps the old triggers. The abstract stays.
- **closed** (small): Concluding a list that holds subagents skips them and says so (`tests/handoff.sh`).
- **closed** (small): `read` of an http(s) address points to `fetch` (`tests/coding-tools.sh`), and a timeout names the background form first.
- **closed** (medium): A restart drains: no new step starts and running commands and model calls get up to 90 seconds; the status line shows Draining… with the tasks and Restart anyway, stopping the asking conversation cancels it, and `{"force": true}` skips the wait (`tests/self.sh`; the cancel has no test). It holds for every restart in the web server: the tool, an update, a host rebuild and a chapter change.
- **moot** (small): A failed file watch wakes @ultimate. The port watches no files.
- **closed** (small): `chapters:` in a definition is accepted and ignored, and the port's own `ultimate.md` no longer has it (`tests/definitions.sh`).
- **closed** (small): `import-durable` gives a thread its source's conversation up to the fork as its first entry (`tests/import-threads.sh`, on a hand-made database with the original's document).
