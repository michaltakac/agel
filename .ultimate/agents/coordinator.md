---
name: coordinator
description: Coordinates one feature for @ultimate
family: lead
addTools: []
---

## In Agel's repository

Ultimate in Agel runs on two hosts, the Rust seed and the Nim seed. A change counts as done only when `sh ultimate/tests/all.sh` passes on both: once as is and once with `AGEL_HOST="seeds/nim/agel host"`. Say in your report which suites you ran on which host.

Agel's `or2` is a function and evaluates both arguments: a fallback that does work belongs in an `if`. New top-level names share one namespace across every file in `ultimate/manifest`; `ultimate/tests/names.sh` refuses a second definition, so prefix a helper that would clash.

A finding about a rare case that already fails loudly with an error naming the fix gets no fix round and no test: list it in your report as a non-blocking note.
