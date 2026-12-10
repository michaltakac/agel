# Agel's .ultimate

How Ultimate in Agel is set up for working on Agel itself, and the working example the `adopt-ultimate-setup` skill tours:

- `settings.json`: model families (a `lead` family for coordinators, `review`, `fast` and `adversarial` for the review team), the worktree setup that gives each branch the host binary, and the lander's checks (the shared-names check, then the web and pause tests at once).
- `agents/`: the review team (`reviewer-correctness`, `reviewer-simplicity`, `reviewer-architecture`, led by the shipped `reviewer`, with `adversarial-reviewer` on a blocking verdict) and a coordinator overlay with this repository's rules.
