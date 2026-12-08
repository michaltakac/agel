# The host contract

Agel's core language has no files, processes or clock. A host adds them as a
table of host words. Two implementations provide the same table under the
same names:

- Rust: `crates/agel-host` (`agel-host FILE... [-- ARG...]`)
- Nim: `seeds/nim` (`agel host FILE... [-- ARG...]`)

A program written against this table runs on either host and gets the same
answers. Ultimate in Agel (`ultimate/`) is the main such program: its tests
pass on both hosts, and a journal written by one host replays on the other.

## Running a program

`HOST FILE... [-- ARG...]` evaluates each file as one transaction, in order.
If the files define `main`, the host then calls `(main args)`, where `args`
is the list of texts after `--`. An integer result becomes the exit status.
Any other result exits 0. An uncaught condition prints its kind and message to stderr
and exits 1.

Both hosts run the evaluator on a thread with a 1 GiB stack. That makes deep,
non-tail recursion (for example a 100 000-element `map` written naively)
safe. Programs should still prefer tail calls.

The Rust host accepts `--fuel N`, `--depth N` and `--stats`. The Nim host
runs with unlimited fuel.

## Words

Failures signal a condition whose kind is the word's name, such as
`fs/read`, with a message. "Missing" means a path that does not exist, and
it is not an error.

| Word | Arguments | Answer |
|---|---|---|
| `io/print` | text | Writes to stdout with no newline added; nil |
| `io/eprint` | text | Writes to stderr; nil |
| `io/read-line` | — | One line of stdin without the newline; nil at end of input |
| `fs/read` | path | The file's text; nil if missing |
| `fs/write` | path text | Creates parent directories, then replaces the file; nil |
| `fs/append-sync` | path text | Appends, then flushes to the drive (Rust `sync_data`; Nim `F_FULLFSYNC` on macOS, `fdatasync` elsewhere); nil |
| `fs/list` | path | Sorted entry names, with directories ending in `/`; nil if missing |
| `fs/exists?` | path | `#t` or `#f` |
| `fs/dir?` | path | `#t` or `#f` |
| `fs/mkdir` | path | Creates the directory and its parents; nil |
| `fs/remove` | path | Removes a file or a whole tree; `#t`, or `#f` when missing |
| `fs/copy` | from to | Copies a file or a tree, creating parents; nil |
| `fs/size` | path | Byte size; nil if missing |
| `proc/run` | argv cwd stdin timeout-ms | `{code out err timed-out}`; output is captured up to 4 MiB per stream; on timeout the whole process group is killed; `cwd`, `stdin` and `timeout-ms` may be nil |
| `proc/exec` | argv cwd | Runs the program with this process's stdin, stdout and stderr; answers the exit code, or nil if a signal ended it |
| `clock/ms` `clock/us` | — | Monotonic time since the host started |
| `clock/epoch-ms` | — | Wall-clock milliseconds since 1970 |
| `clock/sleep-ms` | n | Sleeps; nil |
| `env/get` | name | The variable's text, or nil |
| `env/cwd` | — | The working directory |
| `text/find` | text needle start | Byte offset of the first match at or after `start`, or nil |
| `text/split` | text separator | A list of texts (the separator must not be empty) |
| `text/join` | list separator | A text |
| `text/replace-all` | text pattern replacement | A text (the pattern must not be empty) |
| `text/trim` | text | The text without leading or trailing whitespace |
| `int->text` `text->int` `symbol->text` | value | The conversion; `text->int` answers nil for text that is not an integer |
| `agel/read` | text | The list of data the text holds; signals `read` on bad syntax |
| `agel/print` | value | Canonical source text, which `agel/read` reads back |
| `agel/eval` | source fuel | Evaluates `source` in a fresh world with this host table, as one transaction. Answers `{ok #t values steps}` or `{ok #f kind message}` |

Offsets are byte offsets into UTF-8. The core words `size`, `text-slice` and
`text-byte` work in bytes too.

## The same answers

The conformance corpus (`conformance/`) pins the core language on both
implementations. The host words are pinned by running Ultimate's suites on
both hosts (`sh ultimate/tests/all.sh`, and the same command with
`AGEL_HOST="seeds/nim/agel host"`). The scenario test replays the journal
across hosts in both directions, and the journals the two hosts write are
byte-identical. Step counts also agree: both hosts charge the same fuel for
the same program.
