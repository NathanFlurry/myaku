# Moving from Tokio, item by item

Each page of this guide ends with a table of names. This page is about **behaviour: code that was carried over line by line, compiles, and does
something else.** Read the bold rows first.
The reasons, and what is left out on purpose, are on [a page of their own](../from-tokio.md).

## Example

```blood
/// Tokio drops a task that is aborted before its first poll. Here its body runs, and its first wait fails.
fn cancelled_at_once() -> str needs { std.tasks.Tasks, std.sys.Poll } {
    let ran = std.sync.Atomic.new(false)
    let body = std.tasks.TaskSet.run<std.time.Duration, (), str>(.{}, { move d => { ran.store(true, std.sync.Ordering.SeqCst); let _ = try std.tasks.sleep(d) } }) { set =>
        let start = set.spawner()
        if start.start(std.time.seconds(3600)) is .Ok(key) { let _ = set.cancel(key) }
        start.release()
        set.close()
        let _ = try set.wait_idle()
        if ran.load(std.sync.Ordering.SeqCst) { "its body ran" } else { "it never ran" }
    }
    body
}
```

```blood
/// The queue is open and empty, and the block is cancelled: std's queue says "closed" all the same.
fn receive_when_cancelled(jobs: std.sync.Receiver<u64>) -> (str, str) needs { std.sys.Poll } {
    let stop = myaku.Cancel.new()
    let std_says = "nothing"
    let myaku_says = "nothing"
    let _ = stop.scope() {
        stop.cancel()
        std_says = match try jobs.recv() { .Ok(_) => "a job", .Err(_) => "closed" }
        myaku_says = receive_one(jobs)
    }
    stop.release()
    (std_says, myaku_says)
}
```

```blood
/// A task-local value of Tokio is unset in a task that was spawned under it. Here the child has a copy.
fn child_sees(key: std.tasks.LocalKey) -> u64 needs { std.tasks.Tasks } {
    std.tasks.with_local(key, 7) { scope { let child = fork { std.tasks.local_get(key) }; child.join_ok() } }
}
```

[`15_differences.blood`](examples/15_differences.blood) prints:

```text
a task cancelled at once: its body ran
a deadline that had passed: the block did not start
a receive in a cancelled scope: std says closed, Myaku says cancelled
two arms ready, 100 waits: the first won 100
a child sees the value of its parent: 7
```

## Tasks

| Tokio | Here |
|---|---|
| `spawn` and drop the handle: the task goes on alone | **There is no detached task.** A `fork` that nobody joins does not compile. Long-lived tasks belong in a [set](02-task-sets.md) that is opened near `main` |
| `abort` stops one task | **`Task.cancel` cancels its whole scope,** siblings included. To stop one task, start it in a set and use `cancel(key)`, or give it a [token](03-cancel.md) |
| A task aborted before its first poll never runs | **Its body runs,** and its first wait fails. So a value that was moved in can be closed. `TaskSet.run_or_return` skips the body and hands the value to a second block |
| `JoinSet` keeps results until they are read | `std.tasks.TaskSet` drops them unless opened with `keep_results: true`. **`myaku.task.Keyed` keeps them,** in a queue without a limit: read them, or open it with `keep_results: false` |
| A task that finished before its abort gives its value | The same: a value counts unless the cancel cut a wait of that task, or the task asked whether it was cancelled |
| Idle workers steal every ready task | The same, also for tasks that have run before |
| A loop that spins until another task acts, with two or more workers | Works there too, and never ends with one core. Put `std.tasks.fiber_yield()` in it, or better, [wait](08-watch-and-broadcast.md) |
| A task-local is unset in a spawned task | **The child has a copy.** Such a value may name something that has ended |
| A panic ends one task | **A trap ends the process,** unless the task is in a set opened with [`isolate`](16-traps.md) |
| Deep recursion runs on the worker's stack of 2 MiB | **A task has 256 KiB,** and running out ends the process: [Stacks](17-stacks.md) |
| As many tasks as memory allows | **About 30,000 with Linux's default settings.** Then a set refuses, and a plain `fork` ends the process: [how many fit](17-stacks.md#how-many-tasks-fit) |

## Cancel

| Tokio | Here |
|---|---|
| The future is dropped at its next `.await`, and destructors run | **The wait fails with `Cancelled`, and the task goes on.** It cleans up in its own code. Code that swallows the failure keeps running |
| No wait survives an abort | **Some waits go on:** `join`, `Lock.with`, `RwLock.read` and `write`, and in std `Mutex` and the plain waits of `Latch` and `Semaphore`. Most have a twin whose name ends in `_cancel`; `join` and `Mutex` do not: [the table](03-cancel.md#what-a-cancel-ends) |
| A receive that is cancelled is just gone | std's `recv` fails **`ChannelClosed` on an open queue.** `recv_cancel` and `myaku.queue.recv` say `Cancelled` |
| Whether a ready item is still delivered depends on the poll order | One rule for Myaku: a wait that starts in a cancelled scope fails and takes nothing. **std's `recv` hands out the item,** and so does `oneshot` with an answer that is there |
| `cancelled()` is ready each time it is asked | The same. So an [arm](05-select.md) for it wins every turn: turn it off after the first |
| An abort has no reason | The same: `Cancelled` carries none. `all { }` raises the failure of the arm that failed first, and not the `Cancelled` of the others |

## Time

| Tokio | Here |
|---|---|
| `timeout` polls the work first, then looks at the clock | A value the block returned counts here too. **But a deadline that has passed does not start the block.** `deadline_work_first` does |
| The value wins over a timer that fires at the same moment | The same, unless the deadline cut a wait inside the block, or the block asked `std.tasks.scope_cancelled()` and got `true`: then the answer is `None`, whatever the block returned. The forms with `strict` in their name drop every late value |
| A timer beside a long computation fires on another worker | The same with several cores. With one, it waits until the computation gives way |

## Select

| Tokio | Here |
|---|---|
| Branches are looked at in random order; `biased;` turns that off | **Arm order is priority.** A busy first arm starves the rest. `wait_fair` and `wait_random` do not |
| The branch that won has the value | **The arm says "look".** Another task may have been faster, so `take` can answer `Empty`: go round again |
| A branch that is gone leaves nothing behind | Take an arm out with `remove`. It hands a wake of a `Notify` that was not seen to the next waiter |
| A new future on every turn | **Make and bind arms before the loop.** Each `attach` of a queue or a watch adds a binding that stays until the arm is gone |

## Queues, wakes and locks

| Tokio | Here |
|---|---|
| A `WeakSender` stops working when the last sender is gone | The same for `Tx.downgrade` of `myaku.queue`. **`myaku.queue.weak`, for std's channels, keeps the queue open** until its owner calls `clear()` |
| A `&mut Receiver` is lent and comes back | **`with_receiver` closes the queue when its block ends,** if that was the only receiver. `lend_receiver` does not |
| Two `notify_one` wake twice | **Two wakes of one arm become one** if its select has not looked in between. After a wake, take all the work there is |
| `notify_waiters` wakes all at one moment | The same for tasks in `wait()`. Arms fire one after the other |
| Readers of an `RwLock` run at the same time | The same, and a reader may wait |

## Sockets, files and processes

| Tokio | Here |
|---|---|
| `io::copy` flushes when the reader has nothing | `myaku.io.copy` calls your `write` with no bytes after every step. **A writer with a buffer has to flush then** |
| `kill_on_drop(true)` | **Nothing kills a child when its handle goes.** Write a `defer` that kills it and waits for it |
| A cancelled DNS lookup returns at once | The same on cheap tasks. With a thread per task, the caller waits for the resolver |

## The runtime

| Tokio | Here |
|---|---|
| Up to 512 blocking threads | **Fewer on most machines:** about 150 `std.tasks.blocking` calls at once with up to 16 cores. [How many](../limits.md#blocking-calls-that-wait-for-each-other) |
| If no thread can be had, the call waits in line | After about 1 s **the task makes the call on its own core** and says so on standard error: [blocking calls](10-blocking-calls.md) |
| `Handle::metrics()` | `std.tasks.runtime_stats()`: [looking inside](14-looking-inside.md) |
| Functions that exist work | The same: no public function of the runtime is a stub |
| Runs on every platform | **Cheap tasks need Linux on x86-64.** Elsewhere every task is a thread, and a line on standard error says so |
