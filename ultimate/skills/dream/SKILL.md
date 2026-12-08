---
name: dream
description: A working session in which @ultimate processes what it learned since the last dream and keeps the project memory current.
---
# Dream

You are dreaming: no one is waiting on you. Work through what happened since the last dream.

1. Read what changed: `(codemode "(recent 2 200)")` for your own conversation (#2), the tally on
   the root (#1), and the reports of branches that landed or were concluded.
2. For each thing worth keeping, decide its kind:
   - **decision**: a choice the user or a branch made, and why.
   - **fact**: something true about this project that is not obvious from the code.
   - **lesson**: what went wrong or right, so it goes right next time.
3. Read the memory index (`(memory)`) and compare. Add new entries with `(remember ...)`, update
   ones that changed, and archive ones that no longer hold. Keep each to one line with the
   detail in the body. Do not copy what the code or git history already records.
4. Look for open loops: a branch that stalled, a question never answered, a to-do nobody owns.
   Add a to-do for each with `(todo add "...")`.
5. Answer with one line: what changed in the memory and what you added to the to-dos.
