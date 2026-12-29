# The stackful-task patch set

This fork of Blood runs `std`'s tasks on stacks of their own instead of on OS threads (Linux x86-64).
Provide `std.tasks.FiberTasks`, or set `BLOOD_TASKS=fibers` to move everything on `PoolTasks` over.

New code sits in files of its own: `std/rt/fiber*.blood`, `std/tasks/*.blood` and, for small functions, `std/extras/*.blood`. A change in an upstream
file ends in `// fork:fiber`.

| Script | Checks or builds |
|---|---|
| `build.sh <out>` | the compiler and std store of this checkout, into `<out>` |
| `symbolize.sh <program built with BLOOD_KEEP_SYMS=1> [file]` | Puts names in place of the offsets (`+0x1a2b3`) that a list of tasks, a stall line or a backtrace of a program without symbols gives. The variable is set for `blood build` and keeps the symbol table of the same code; `--symbols` makes other code and is refused |
| `suites.sh <blood> <workspace>` | std's task and sync suites, and Blood's TLS, HTTP and WebSocket suites (`protocols/`), on threads, on one scheduler (`fibers`), four (`fibers4`) and eight (`fibers8`), and on four with a move at every wait (`migrate`), against `failing-on-*.txt`. Each layer prints two count lines. On schedulers the tests that busy-wait give way in those loops (`yield-in-spins.awk`) |
| `names.sh <blood> <workspace>` | every public name the fork adds, from a package outside std, and every name on the page [names/NAMES.md](names/NAMES.md), which says what std calls the things that Rust and Tokio users look for |
| `tls-check.sh` | every thread-local word is listed in `tls-words.txt`, and the switch swaps the tasks' |
| `tls-scan/run.sh <input>` | no machine code uses a thread's address after a call in which the task may have moved, but for `tls-scan/allow.txt` |
| `tls-src-check.sh` | no function of `std/` keeps a `rt_tls_addr` result in a local across a call that can wait |
| `tls-audit.sh` | every template of the compiler and every function of `std/` that reads a thread's address has a line with a verdict in `tls-audit.txt` |
| `tls-audit.sh --text <.ll>` | the same, and no emitted text uses such an address after a call, but for the lines that say `held` or `leaf` |
| `tls-scan/check.sh <input>` | both, and their own test. `tls-scan/README.md` says how to read a finding. All three exit 0 on std built by this compiler |
| `tags-check.sh <upstream commit>` | every change in an upstream file is tagged |

`words.txt` says which patch may take which free words of a task's block, of a scheduler's page and of the page they share.

`BLOOD_TASKS_CHECK=1` makes every switch between tasks check that no unlisted thread-local word is in
use; the process traps if one is.

The variable has no effect on a program started as `blood`: the compiler recurses deeper than a task's stack.

## Tasks move between cores

With two schedulers or more, a task that has run may go on under another scheduler after any wait and any yield: a
scheduler with nothing to do takes ready tasks from one that has more than it runs. This is the default in a program
built by this compiler, which reads a thread's address anew after each call and says so with a stamp in the binary. A
program without the stamp, one built by the stock compiler for instance, keeps each task that has run on its scheduler.

**`BLOOD_FIBER_STEAL=0` turns it off** for a process. Tasks that have run then stay, as before; fresh ones are still
placed on any scheduler. Use it to learn whether moving is the cause of a fault.

What code on cheap tasks may no longer assume:

| Assumption | Now |
|---|---|
| Tasks that started on one core take turns, so shared data needs no lock | False. Any two tasks can run at the same moment. Use a lock or an atomic |
| A task sees the same OS thread before and after a wait | False. `std.perf.thread_id` may change. A task's identity is `std.tasks.job_id()` |
| Counters of a thread (allocations, a profiler's counts) read before and after a wait belong to this task | False. Measure with one scheduler or with `BLOOD_FIBER_STEAL=0` |
| What a C library keeps per thread (an error queue, `errno` read later, a lock with an owner) survives a wait | False, unless the code is inside `std.tasks.pinned() { }` or runs in `std.tasks.blocking`. A task with a frame of C below it stays by itself |
| Ready tasks of one core run in the order in which they became ready | False. Only test mode, with one scheduler and a seed, keeps an order |
| A socket belongs to the core that first read it | Not to be relied on. The task may go on elsewhere, and its socket is watched there |
| `spread: false` keeps the members of a set on the core that starts them | It is a hint. To keep them together, pin them |
| A watched signal is blocked on the thread that opened the watcher | It is blocked in every scheduler's thread, and C code there sees that mask |

What holds as before:

- Values under a `LocalKey` follow the task. Its stack and frames keep their addresses.
- `blocking` bodies run on helper threads.
- A std `Mutex` belongs to the task that locked it, so a task that moved can unlock it.
- The thread that opened a scope runs its own task, and that task never moves: main stays on the main thread.
- A `std.sys.Uring` that was opened on a cheap task takes calls wherever the task goes on. One that was opened outside
  cheap tasks takes them from that thread alone.

## Forced moves

`BLOOD_FIBER_MIGRATE=1` sends a task on to another scheduler at every wait and every yield. It is for tests of the
runtime only: it finds code that assumes a task stays on its thread. It needs two schedulers or more, and does nothing
in test mode (a paused clock or a seed). With stealing on, a task whose
new scheduler is awake when it becomes ready may still be taken by another one, the old one too. `std.rt.fiber_handoff_test(migrate, delay, hold)` turns it on and off inside a process, and
can also hold each task back between its link in the wait table and its switch.

`suites.sh` runs std's suites under it (`migrate`). What each kind of wait does there:

| Path | Under forced moves |
|---|---|
| A wait on a word and its wake, a yield | Safe. `std/rt/fiber_handoff_tests.blood` has the pattern: raw tasks that wait through `FIBER_OP_PARK_ON` and `FIBER_OP_GO`, and use the scheduler each answers for the next call |
| The end of a raw task | Safe on any scheduler: the counts belong to the scope's tree |
| The thread that opened a scope, the task that runs deadlines, a task inside `std.tasks.pinned` | They never move, so they may use any wait |
| An `@export` frame or a drop across a wait | The task stays until it has left the frame or the drop |
| A wait on a word with a time limit, a sleep | Safe. The timer stays in the first scheduler's heap, from which any thread may remove it. `std/rt/fiber_timer_move_tests.blood` has the pattern, with `FIBER_OP_PARK_FOR` |
| The wait of a poller | The task stays |
| Any other wait on a socket, pipe or file | Safe: it reads its scheduler again after the wait. `std/rt/fiber_edge_move_tests.blood` |
| A deadline around a wait | The deadline itself is safe: `fiber_deadline_add` on one scheduler, `fiber_deadline_remove` on another. The scope that `with_deadline` puts around the block is as safe as the wait inside |
| Allocations, budgets | Safe: both are the task's own. `std/rt/fiber_words_tests.blood` |
| A `std.sys.Uring` opened on a cheap task | Safe. `std/sys/uring_move_tests.blood` |
| `std.hot` | Safe: a box belongs to the task that made it |
| A lock of a C library across a wait | **Not safe** outside `std.tasks.pinned` |
| Code that reads a thread-local word before and after a wait in one function | Safe with this compiler, which reads the address anew after each call; **not safe** with the stock one, nor in a loaded library (`--emit cdylib`) |

A patch that makes a path safe changes its row here.

## Limits

What this patch set does not do, for someone who carries it or builds on it.

### What it needs

| Limit | More |
|---|---|
| **Cheap tasks need Linux on x86-64.** Elsewhere `FiberTasks` runs each task on a thread and says so once on standard error | The switch is 64 bytes of machine code in `std/rt/fiber_stack.blood`, written for that system only |
| **The host must allow a page that was written to be made executable.** Where it does not (`MemoryDenyWriteExecute=yes` in a systemd service, some hardened kernels) `FiberTasks` runs each task on a thread and says so once on standard error | `std.rt.fiber_supported()` answers `false` there |
| **Each stack takes two memory maps, so the default `vm.max_map_count` leaves room for about 30,000 tasks** | The way that takes one map for 64 stacks needs Linux 6.13. It is written and was never run |
| **Moves between cores and contained traps need a program built by this compiler** | With the stock compiler a task that has run stays on its core, and a trap ends the process whatever `isolate` says |
| **Tests link with LLD.** With GNU `ld` the link of a test build failed | `ld.lld` on the `PATH` |

### What it does not try

- **No preemption.** When every core computes, timers and sockets wait. The compiler marks no place where a computation could be stopped.
- **No stack that grows.** Blood hands out plain addresses into a stack and describes no frame, so a stack cannot be moved.
- **No end of a task on a stack overflow, only of the process.** It can hit while the runtime holds a lock or the allocator is half through a change.
- **No check of memory order between cores.** There is no race detector and no model checker for Blood. Seeded orders, forced moves and long runs stand in for them.

### Blocks and failures

`with_deadline`, `with_cancel` and `shielded` do not name `needs { Tasks }`: a block given to a function that does is checked like the body of a `fork`, and no
failure may leave one. So they take cheap tasks or threads, whichever run, and never a `Tasks` layer of your own. A function built on them must not name
the need either if its block can fail.

### What the compiler refuses

Refusals, never wrong results. Stock Blood 0.0.19 refuses the first three too.

| Refused | Write |
|---|---|
| `items.view_linear()[0].call()` where the element holds a lock or an atomic | `let view = items.view_linear()`, then `view[0].call()` |
| `with_deadline(at) { f(mut v) }` in a function where `f` is a parameter and the type of `v` is a type parameter | A trait operation in place of `f`, or let the caller, who knows the type, make the block |
| `look(if first { a } else { b })` with two linear values | `if first { look(a) } else { look(b) }` |
| `let c = std.sync.Shared.view(h)`, then `c.count.fetch_add(..)` | A function that takes `c`, or `std.sync.Shared.with(h) { c => .. }` |

### Blood's packages, as they are

They are Blood's own and not changed here:

- **`pkg/tls`, after a failed send:** the session ends, and an answer that the peer had sent before is dropped. A server keeps the connection open until its
  answer was read.
- **`pkg/tls`, after its closing message:** the session can no longer read, though the protocol allows it. The side that waits for an answer closes last.
- **`std.Map` and the sorted map** copy a value that is read unless you ask for a view, and the sorted map has no change in place.
- **SQLite written in Blood** (a copy of `pkg/bsqlite`) took about nine times as long as C SQLite for a small commit without disk syncs, 267 us against 28 to 31. Where that counts, call the C library in
  `std.tasks.blocking`.
