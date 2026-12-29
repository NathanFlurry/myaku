# Limits

What the library and the runtime under it cannot do, or do in a way you may not expect, and what to do about it. **The first four
can end or stop a whole process: read those before you go to production.**

| Limit | What to do |
|---|---|
| [A computation is not interrupted](#a-computation-is-not-interrupted) | `checkpoint` in loops, `blocking` for calls |
| [Stacks do not grow](#stacks-do-not-grow) | Limit how deep input may nest |
| [The number of tasks has an end](#the-number-of-tasks-has-an-end) | Raise `vm.max_map_count`, start tasks in a set |
| [Blocking calls that wait for each other](#blocking-calls-that-wait-for-each-other) | Never wait in one for another |
| [What a contained trap leaves behind](#what-a-contained-trap-leaves-behind) | Guards, and a restart after some number |
| [Waits that a cancel does not end](#waits-that-a-cancel-does-not-end) | The forms that end in `_cancel` |
| [A cut send does not say how much was sent](#a-cut-send-does-not-say-how-much-was-sent) | Close the connection |
| [Work that has begun is not taken back](#work-that-has-begun-is-not-taken-back) | Give the call a limit of its own |
| [Tasks that stay on their core](#tasks-that-stay-on-their-core) | Keep what they do short |
| [Sockets changed behind the runtime](#sockets-changed-behind-the-runtime) | Tell it with a call |
| [Selects](#selects) | One arm for a socket |
| [64 task-local values](#64-task-local-values) | One key into a table of your own |
| [Timers and machine sleep](#timers-and-machine-sleep) | Do not count on a wake at the minute |
| [Linux on x86-64 only](#linux-on-x86-64-only) | |
| [Hosts that forbid new machine code](#hosts-that-forbid-new-machine-code) | Allow it for the service |
| [A thread per task](#a-thread-per-task) | `checkpoint` in loops of ready waits |
| [Tests and proofs](#tests-and-proofs) | |

What works differently from Tokio, and what is left out on purpose, is on [its own page](from-tokio.md).

## A computation is not interrupted

**There is no preemption.** A task gives its core away when it waits, and at no other time. A cancel or a deadline does not reach
a loop that never waits either.

- **With several cores,** idle ones take over the tasks and timers that stand behind the computation.
- **When every core computes, everything else stands still:** timers, sockets, cancels. No spare thread steps in.
- After 100 ms in which something waited, a line on standard error names the task.

A loop gives way like this:

```blood
/// A loop that never waits. `checkpoint` gives other tasks a turn, and is where a cancel or a deadline ends the loop.
fn add_up(n: u64) -> u64 fails { std.tasks.Cancelled } {
    let sum: u64 = 0
    for i in 0..n {
        std.tasks.checkpoint()?
        sum += i % 10
    }
    sum
}
```

It is part of [`10_thumbnails.blood`](guide/examples/10_thumbnails.blood). For a call you cannot change there is `std.tasks.blocking`:
[blocking calls](guide/10-blocking-calls.md).

*Why:* the compiler marks no places at which a computation could be stopped safely.

## Stacks do not grow

**A task has 256 KiB of stack unless you ask for more, and running out ends the process,** also in an isolated set. The usual cause is a
function that calls itself as often as its input says. Refuse input that nests too deep, whatever the stack:
[stacks](guide/17-stacks.md) shows how, and how to run one call on a larger one.

*Why:* compiled code holds plain addresses into its stack and nobody knows where they are, so a stack cannot be moved to a larger place.
An overflow can hit in the middle of the runtime's own work, so it cannot be kept in one task.

## The number of tasks has an end

**Linux's default settings leave room for about 30,000 tasks at once,** because each stack takes two of the 65,530 memory maps a process may have. A set then
refuses the start and hands the value back; **a plain `fork` ends the process.** Raise `vm.max_map_count` for more. When the limit leaves room for
fewer than 100,000, a line at the start says how many.

On Linux 6.13 and later a stack needs far fewer maps. **That path is written and has never been run.**

## Blocking calls that wait for each other

**Two blocking calls can wait for each other for ever.** Only so many `std.tasks.blocking` calls run at once. If all of them wait for one that is still in line,
nothing goes on. The sign is a line on standard error after 1 s, "all of its kind are at work", and `queued` in `runtime_stats().helpers`.

**How many run at once depends on the machine: with up to 16 cores about 150,** with 32 cores about 400, and never more than 512.

- The process keeps to 16 threads for each core it may run on, or 256 if that is more. It holds about 100 of them back for files, name lookups and logs, so 512 calls take
  about 39 cores. A container's share of processor time does not count here, only which cores it may use.
- A limit on threads lowers that: the process uses at most a quarter of `ulimit -u` or of a container's `pids.max`. With a `pids.max` of 1,024 about 150 calls run at once on any machine.
- `BLOOD_BLOCKING_THREADS` can only lower the number.

A `blocking` that the block calls itself is no such case: it runs in place. **One in a task that the block forks is:** it needs a second thread.

## What a contained trap leaves behind

`SetOpts { isolate: true }` keeps a trap in its task. **It bounds the damage and does not undo it:** no `defer` runs, and memory, sockets, files and
permits of the task are lost, unless a guard gives them back. [Traps](guide/16-traps.md) lists what becomes of each, and which traps still end the
process. A program that isolates should count its traps and restart after some number.

## Waits that a cancel does not end

The waits of this library are in [a table of their own](cancel-table.md), which the tests write. These waits of the standard library go on in a cancelled task:

| Wait | Use instead |
|---|---|
| `Mutex.lock`, `Mutex.with`, `Mutex.with_try`, `Shared.with_mutex` | **There is no other form.** Hold a std mutex only over work that does not wait, and use `myaku.Lock` for the rest |
| `Semaphore.acquire`, `with_permit` | `acquire_cancel` |
| `Latch.wait`, `Barrier.wait` | `wait_cancel` |
| `Latch.arrive_and_wait` | `count_down`, then `wait_cancel` |
| `recv_timeout`, `acquire_timeout`, `wait_timeout` | Their time ends them. Or the form with `_cancel` under a deadline |
| `join`, the end of a scope or of a set | Nothing: the tasks were cancelled too, and the wait ends when they have |

**A task that ignores its cancel holds up whoever waits for it,** for as long as it likes. `shutdown` of a set takes a limit and says which tasks are left.

## A cut send does not say how much was sent

**When a cancel or a deadline cuts a send, the other side may have a first part of the bytes.** That holds for `send` of `std.sys.Net`, for
`PipeEnd.write` and for `myaku.io.copy`. Nothing more can be sent after that without garbling the stream, so close the connection. A caller who has to
go on uses `PipeEnd.write_some`, which answers how much it wrote.

Queues never send in part. But the plain `Tx.send` and `Writer.write` drop an item that they could not send before the cancel; `send_or_back` and
`write_or_back` return it.

## Work that has begun is not taken back

A cancel or a deadline does not stop these. The task waits for them, except where the table says so:

| Work | In a cancelled task |
|---|---|
| A `std.tasks.blocking` call that a helper thread has begun | Runs to its end, and its answer counts |
| Reading or writing a file | The same. A stuck disk holds the task, and so a shutdown |
| A DNS lookup | The task goes on at once, and the lookup ends by itself. With a thread per task, the task waits |
| A child process | Runs on. Nothing kills it when its handle goes: write a `defer` |

## Tasks that stay on their core

A task may go on on another core after any wait. **These do not, so a computation on their core holds them up although others are idle:**

- the task that a thread began with, `main` above all;
- a task inside `std.tasks.pinned() { }`;
- a task that waits while C code is below it on its stack, because C called an exported Blood function;
- a task that waits while values are being dropped.

A function that C calls back through a function pointer is not noticed. If it waits, call the C function inside `pinned`. The same goes for a C library that
keeps something per thread, such as an error queue.

In a child of the system call `fork(2)` the other cores' threads are gone, though the runtime still counts on them, so a scope there may hang. Call `exec` and nothing else.

## Sockets changed behind the runtime

The runtime remembers what it knows of a socket. Code that uses C calls on one has to tell it:

| You did | Otherwise | Call |
|---|---|---|
| Closed a descriptor with a C call | A wait on the next socket with that number may start with a pause | `std.rt.fiber_fd_forget(fd)` |
| Changed `O_NONBLOCK`, `SO_RCVTIMEO` or `SO_SNDTIMEO` | The next wait goes by the old setting for up to 20 ms | `std.rt.fiber_fd_changed()` |

`std.sys.Net` and `std.os` do this by themselves.

## Selects

- **A select takes each socket once.** A second arm for the same socket fails `Exists`. Wait for reading and writing with one arm and `set_interest`.
- **Do not turn off the arm of a socket that may be ready.** The other waits then look again every millisecond. `set_interest` with `None` has no such
  cost.
- **Arms of one `Notify` in several selects fire one after another.** Tasks in `Notify.wait` are woken at one moment.
- **An arm keeps no place in a line.** An arm for a permit or for room in a queue says that there is some; another task may take it first. A task that
  must have its turn waits with `acquire` or `reserve`.
- **A wait looks at every arm,** so it costs more with more arms.

## 64 task-local values

**A program has 64 of them, each one `u64`,** libraries included. One more `LocalKey.new` ends the process; `LocalKey.try_new` answers `None`. For more, let one value be a
key into a table of your own.

## Timers and machine sleep

**Time goes on while the machine sleeps,** so a deadline that passed meanwhile has passed. But nothing wakes the machine for it, and an idle process may notice late: the kernel does
not count the sleep in a wait that is under way. The timer fires when that wait ends or when anything else wakes the process.

## Linux on x86-64 only

**Cheap tasks need Linux on x86-64.** Anywhere else every task is a thread, and a line on standard error says so. Programs run there, but a hundred thousand
tasks do not fit. macOS and arm64 were not tested.

## Hosts that forbid new machine code

The code that switches between tasks is written into a page of memory at the start, and the page is then made executable. **Some hardened hosts refuse that,**
for example a systemd service with `MemoryDenyWriteExecute=yes`. Every task is a thread there, and a line on
standard error says so. Programs run, but a hundred thousand tasks do not fit. To have cheap tasks, allow it for the service. A program that
gives the right up itself after its first task keeps its cheap tasks.

## A thread per task

With `std.tasks.PoolTasks`:

- **On one core, a loop that takes from a queue which always has an item gives nobody a turn.** Call `std.tasks.checkpoint()` in it. `std.sync.wait_any` does so by itself.
- There are 64 threads for blocking calls. A call that finds none free is made by its caller.
- `std.tasks.runtime_stats()` answers 0, and a clock cannot be stopped.

## Tests and proofs

- **On a stopped clock or with a seed,** tasks run on one core and `blocking` runs its block there, after one turn for the others. So it must not wait
  for one of them.
- **A deadlock over a socket is not found:** a task that waits for a socket counts as one that will be woken.
- **There is no race detector and no model checker for Blood.** What stands in for them are task orders from a seed, runs in which each task changes its core at every
  wait, and long runs under load.
