#!/bin/sh
# Builds the Nim seed and checks it against the shared conformance corpus.
set -eu
cd "$(dirname "$0")/.."
command -v nim >/dev/null || { echo "nim not found: install Nim 2.x" >&2; exit 1; }
nim c -d:release --hints:off --verbosity:0 -o:seeds/nim/agel seeds/nim/agel.nim
seeds/nim/agel conform conformance/core
