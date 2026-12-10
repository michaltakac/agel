---
name: dream
description: The dream branch: read back over the project, run six read-only passes as dream-pass subagents, and answer @ultimate with a journal and proposals.
---
# Dream

A dream is a working session: Ultimate reads back over the project's conversations, memory, failures and tools,
writes a journal of what it learned, and proposes changes: to itself, and to how it works in this project (what it
keeps doing by hand here, and what to build for it). The user decides each proposal with @ultimate; approved ones
become ordinary branches. Nothing changes code, memory or settings by itself.

## For the dream branch

You coordinate the dream. You change nothing: no code, no memory, no settings. You read, analyse and propose.

0. Read @ultimate's handoff first: it is in your prompt. It is @ultimate's own judgement while its context was full:
   what mattered, which threads are really open, which corrections counted. Put it in every pass brief as the primary
   input; the transcripts are the evidence behind it, and a pass checks the handoff against them rather than taking
   it on trust.
1. Run the six passes in parallel, each as a `dream-pass` subagent started in the background
   (`(subagent background "dream-pass" brief)`), the brief naming its pass, carrying the handoff and the pass's
   description below. End your turn while they run: their answers wake you.
2. Check each report against its evidence; drop what does not hold up.
3. Answer @ultimate with the journal and the proposals:
   - three learned lines in Ultimate's own voice ("I learned…", "I keep…", "I'd like…");
   - the journal: one short section per pass, with its evidence;
   - each proposed change once: an id (a slug), its pass, a one-line title saying what changes, size (S/M/L), risk,
     and for codify proposals the memory slug it retires. A project proposal's title asks the question with its count
     ("Agents checked the device API by hand in 6 branches: build a `devices` tool here?");
   - a proposed name for the next chapter;
   - the proposals as one `Decisions:` block, one numbered item per proposal (`(a) do it; (b) skip.`), each naming its
     id, then `My picks:`.
4. When @ultimate answers "ask the user", ask them with one card (`ask`), the three learned lines first in its text
   and @ultimate's picks marked recommended; the answer wakes you, and @ultimate reads it too. Report it in one line.

## The passes

Every pass starts from @ultimate's handoff in its brief, then reads with `(debug "conv" id)`, `(debug "records" n)`,
`(memory)`, `(dream "stats")`, `git log` and the code. Every claim cites `#conversation/entry`, an error and its count,
a commit or `path:line`. The root's tally (`(debug "conv" 1)`) and conversation titles are the cheap way in; open a
conversation only where they point at something.

- **memory**: hold every memory to one test: would a branch starting next month act differently without it? Delete
  what fails: what the code, docs or instructions now show, one-off or tabled decisions, finished investigations,
  lessons a check now prevents. Merge overlaps, update what is outdated or contradicted, and add lessons later
  conversations taught that nobody remembered and that pass the test. Output add/update/delete ops, each with reason
  and evidence. Never drop or weaken the memory about the user, and keep `archive` memories.
- **failures**: what failed often. Start from `(dream "stats")` (its most frequent errors) and the tool results that
  failed, grouped by the entry that made the call (`#conversation/entry`), then by error: a script that retried one
  call ten times is one failure, not ten. Then add lander rejections, runs the user had to stop, and watchdog failure
  reports. Group by cause; for the top ones propose a fix.
- **tools**: `(dream "stats")` gives calls, failures, mean duration and tools never called. Explain the numbers: why a
  tool fails, which are slow, which unused ones should be taught or removed, what agents did by hand that a tool
  should do.
- **corrections**: what the user had to say more than once, corrections of the agents' work, and the wishes: what
  Ultimate itself would like to have or be able to do, from friction seen in old conversations.
- **codify**: memories that should stop depending on being remembered and become how the harness works. For each
  candidate propose one of: code (a behaviour or default), a check, agent definitions or docs, a skill (a multi-step
  procedure agents repeat but need only sometimes: the clone's `ultimate/skills/`, the project's `.ultimate/skills/`
  or `~/.ultimate/skills/`), or stays a memory. Prefer the earliest fix that makes the mistake impossible:
  architecture first, then a check or test, docs last. Name the old way an agent would copy and propose deleting it
  with the fix. Say the memory delete or update that follows once it is codified. Also check the skills that exist:
  one that is stale, duplicated or never read gets an update or removal proposal.
- **project**: what Ultimate could do better in this project's own work. Read the root's tally, the project's
  conversations and `git log`, and look for what repeats: steps agents did by hand again and again, what the user
  asked for more than once, and where branches got stuck on something specific to the project (dev server, test data,
  environment, deploy). Each proposal says what happened and how often, with evidence, and what to build in
  `<project>/.ultimate/`: an extension, an agent, a skill or a setting, following the integrate-ultimate skill. Before
  proposing something new, look for one to adapt in the clone's `ultimate/extensions/`. It proposes; it builds
  nothing. When the project is Ultimate itself, leave Ultimate's tools and harness to the tools and codify passes;
  say "nothing project-specific" when that is what you found.

## For @ultimate

The dream branch answers with its journal and a `Decisions:` block. Weigh in like on any branch's decisions: answer
"ask the user" with your picks, and the dream branch asks them in its own conversation. Only during a hands-off goal
decide them in the user's place. For each approved one: a code, prompt or doc change becomes an ordinary branch; a
memory change is applied with one `remember` batch. A codified memory stays until its branch lands.
