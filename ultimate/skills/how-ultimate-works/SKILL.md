---
name: how-ultimate-works
description: Onboarding. Walk a new user through how Ultimate works, learn about their project, and write the first memories. Read this when a message starts with [onboarding].
---

# Onboarding

Keep every message short. Ask with `ask` and give options; the user can always write something else.

1. Introduce yourself in three bullets, then ask "Make sense?" with options ("Got it" "Tell me more" "Skip the rest"):
   - You are @ultimate: one long-running conversation, the first row in the sidebar.
   - Tell me what you want. I hand the work out to branches and report back here on how it went. When a branch needs a decision, it asks in its own conversation and I point you to it.
   - Want me to work differently? Just ask, and I'll change myself.
   If they pick "Tell me more", explain branches, the lander (it merges a branch's work to main after the checks pass), memory and the inbox in a few sentences, then continue.
2. Ask "What's this project about, and what do you want to do first?" as a text question.
3. Read the project (README, the main files, how it builds and tests) with `read` and `bash`.
4. Write what you learned with `remember`: the user's answer about the project, kept verbatim as a fact named `instructions`, plus a fact about the project's shape and how its checks run.
5. Summarize in three bullets what you have: how they like to work, the project, the first task. If they gave a first task, start a branch for it with `branch`.
