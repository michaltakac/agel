# The host contract

Agel's core language has no files, processes or clock. A host adds them as a
table of host words. Two implementations provide the same table under the
same names:

- Rust: `crates/agel-host` (`agel-host FILE... [-- ARG...]`)
- Nim: `seeds/nim` (`agel host FILE... [-- ARG...]`)

A third, the world domain of [Agel OS](agel-os.md) on seL4 (`boot/os`),
provides the same names without an operating system under them. It has files,
sockets and a console, and runs no processes: a program answers exit code 127,
as a shell does for one that is not installed.

A program written against this table runs on either host and gets the same
answers. UltimateAgel (`ultimate/`) is the main such program: its tests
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

### Event words

A server needs to wait on several things at once: a listening socket,
browser connections, and model or shell processes that run for seconds.
These words never block, except `io/wait`, `net/send` and `net/connect`. A
program loops on `io/wait`, then reads what is ready.

A handle is a positive integer, unique within the process across all kinds.
Text read from a socket or a process is cut at the last complete UTF-8
character; the rest waits for the next read, and an unfinished character
left at the end of the stream becomes U+FFFD. Invalid UTF-8 becomes U+FFFD
(one per invalid run, as Rust's `String::from_utf8_lossy` does). Any other
word given a handle that is not open, or of the wrong kind, signals a
condition named after the word.

| Word | Arguments | Answer |
|---|---|---|
| `net/listen` | port | A listener on `127.0.0.1:port` (0 picks a free port); nil if the port is taken |
| `net/port` | handle | The local port of a listener or a connection |
| `net/accept` | listener | A connection handle, or nil if none is waiting |
| `net/connect` | host port | A connection handle (waits up to 5 s); nil if refused, unresolvable or timed out |
| `net/recv` | conn | The text received since the last `net/recv`; `""` if none; nil once the peer has closed and everything is read |
| `net/send` | conn text | Writes all of it (waits up to 5 s); `#t`, or `#f` if the peer is gone |
| `net/close` | handle | Closes a listener or a connection; nil (closing twice is harmless) |
| `proc/spawn` | argv cwd stdin | Starts a process in its own process group; `stdin` (text or nil) is written, then closed; a handle |
| `proc/open` | argv cwd | As `proc/spawn`, with stdin left open for `proc/write`; a handle |
| `proc/write` | proc text | Writes text to an opened process's stdin, in order, while its output keeps being read (no deadlock on a full pipe); `#f` once stdin is closed or the process is gone. `(proc/write proc nil)` closes stdin |
| `proc/read` | proc | `{out err}`: output since the last `proc/read`, `""` when none |
| `proc/status` | proc | nil while running or while output is still arriving; then the exit code (-1 if a signal ended it) |
| `proc/kill` | proc | Kills the process group; nil |
| `proc/close` | proc | Kills it if running and frees the handle; nil (closing twice is harmless) |
| `io/wait` | handles timeout-ms | The listed handles that are ready, waiting up to `timeout-ms` (nil: no limit) for one; `()` on timeout |

Ready means: a listener has a connection waiting; a connection has at least
one whole unread character or has closed; a process has unread output or has finished. A finished
process or a closed connection stays ready until the program closes it.
`proc/status` answers a code only after both output streams have ended, so
a final `proc/read` after it gets everything.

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
