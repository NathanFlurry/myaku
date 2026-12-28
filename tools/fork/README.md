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
