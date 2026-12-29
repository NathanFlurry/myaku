# Differences from Tokio, and what is left out

Two lists for a review of code that came from Tokio: **every difference that compiles and does something else**, each with its reason, and everything that is
**left out on purpose**. For learning the library, start with the guide page [Moving from Tokio](guide/15-from-tokio.md), which has examples and the
right form for each case. What no program can do here is under [Limits](limits.md).

## Differences that compile

Five of them in one program. This part of it shows the order of arms:

```blood
/// Tokio's `select!` starts at a random branch. Here arm order is priority.
fn wins_of_the_first() -> u64 needs { std.sys.Poll } {
    let sel = myaku.Select.new()
    defer myaku.Select.close(move sel)
    let a = sel.timer()
    let b = sel.timer()
    let wins: u64 = 0
    for _ in 0..100 {
        let now = std.sync.wait_clock_ns()
        sel.set_timer(a, now)
        sel.set_timer(b, now)
        let hit = sel.wait() catch { std.tasks.Cancelled { .. } => break }
        if hit == a { wins += 1 }
    }
    wins
}
```

[`15_differences.blood`](guide/examples/15_differences.blood) prints:

```text
a task cancelled at once: its body ran
a deadline that had passed: the block did not start
a receive in a cancelled scope: std says closed, Myaku says cancelled
two arms ready, 100 waits: the first won 100
a child sees the value of its parent: 7
```

### Tasks

| Here | Why |
|---|---|
| <a id="no-detached-task"></a>**A task cannot outlive its scope.** A `fork` that nobody joins does not compile | A task may borrow from its parent, and nobody can lose one by accident |
| <a id="cancel-one-task"></a>**`Task.cancel` cancels the whole scope,** siblings included | In Blood a scope is what is cancelled. One task of a set stops with `cancel(key)` |
| <a id="cancel-before-the-first-run"></a>**A task that is cancelled before its first run still runs.** Its first wait that a cancel ends fails | The body owns what was moved into it and has to close it. `TaskSet.run_or_return` skips the body |
| <a id="results-of-a-set"></a>**`std.tasks.TaskSet` drops results** unless opened with `keep_results: true`. `myaku.task.Keyed` keeps them, in a queue without a limit | A set with a task per connection would grow for ever |
| <a id="result-after-a-cancel"></a>**The value of a task is dropped if the cancel cut one of its waits, or if the task asked `std.tasks.scope_cancelled()` and got `true`,** whatever it returned after that | Such a value is often the result of half the work. A task that was neither cut nor told keeps its value |
| <a id="task-locals-are-copied"></a>**A child has a copy of its parent's task-local values** | A trace follows the work without a parameter. The value may name something that has ended |
| <a id="traps"></a>**A trap ends the process,** unless the task is in a set opened with `isolate` | Nothing runs on the way out of a trap, so going on is a choice for each set |
| <a id="stack-size"></a>**A task has a stack of 256 KiB,** and running out ends the process | [Stacks do not grow](limits.md#stacks-do-not-grow) |
| <a id="how-many-tasks"></a>**About 30,000 tasks fit by default,** and a plain `fork` past that ends the process | [The number of tasks has an end](limits.md#the-number-of-tasks-has-an-end) |

### Cancel and deadlines

| Here | Why |
|---|---|
| <a id="cancel-fails-a-wait"></a>**A cancel does not drop the task. Its wait fails, and the task goes on.** Code that swallows the failure keeps running | Blood has no destructors, so the task itself cleans up |
| <a id="waits-that-go-on"></a>**Some waits go on after a cancel:** `Lock.with`, std's `Mutex`, `join` and others | They have no way to fail, and cleanup needs them. [All of the library's](cancel-table.md), [and std's](limits.md#waits-that-a-cancel-does-not-end) |
| <a id="closed-for-cancelled"></a>**std's `recv` says `ChannelClosed` when it was cancelled,** though the queue is open. So does `send` | Released code matches on that failure. `recv_cancel`, `send_cancel` and `myaku.queue.recv` say `Cancelled` |
| <a id="ready-item-in-a-cancelled-scope"></a>**In a cancelled scope a wait of the library takes nothing, even if an item is ready. std's `recv` hands the item out,** and so does `oneshot` with an answer that is there | The library has one rule: look at the scope, then take. A `oneshot` receiver is used up by the call, so its answer would be lost |
| <a id="a-passed-deadline"></a>**A block under a deadline that has passed does not start.** Tokio polls it once | Its first wait would fail, so it could only do half of its work |
| <a id="late-values"></a>**The answer is `None` if the deadline cut a wait of the block, or the block asked `std.tasks.scope_cancelled()` and got `true`,** whatever the block returned. The same holds for a cancel and `Cancel.scope`. Any other value counts, as in Tokio | The caller can rely on `None`: the block was told to stop |
| <a id="hidden-cancel-points"></a>**A wait does not show in the text as `.await` does.** Any call that needs `std.sys.Poll` or `std.tasks.Tasks`, or fails `Cancelled`, may wait. **std's locks, latches, semaphores and channels wait too, and nothing in their signature says so** | The signature tells most waits, the call none. [Those that a cancel does not end](limits.md#waits-that-a-cancel-does-not-end) are the ones to look for |

### Select

| Here | Why |
|---|---|
| <a id="arm-order"></a>**Arm order is priority, always.** A busy first arm starves the rest | It is what `biased;` does. `wait_fair` and `wait_random` give the others a turn |
| <a id="an-arm-says-look"></a>**An arm that wins says "look", it has no value.** `take` can answer `Empty` | A losing arm holds nothing, so nothing of it can be lost |
| <a id="bind-arms-once"></a>**Each `attach` of a queue or a watch adds a binding that stays** until the arm is gone | A select is made once and used on every turn. Make its arms before the loop |

### Queues, wakes and streams

| Here | Why |
|---|---|
| <a id="weak-senders"></a>**`myaku.queue.weak` keeps a std channel open** until `clear()`. `Tx.downgrade` works as in Tokio | A std channel does not count weak senders |
| <a id="a-lent-receiver"></a>**`with_receiver` closes the queue when its block ends,** if that was the only receiver. `lend_receiver` does not | std's own rule: no receiver, no queue |
| <a id="two-wakes-become-one"></a>**Two `notify_one` for the same arm become one** if its select has not looked in between | An arm is a flag, not a count. After a wake, take all the work there is |
| <a id="arms-of-one-notify"></a>**`notify_waiters` reaches arms one after another.** Tasks in `wait()` are woken at one moment, as in Tokio | A select looks at its arms without the lock of the `Notify` |
| <a id="copy-does-not-flush"></a>**`myaku.io.copy` does not flush.** It calls your `write` with no bytes after every step; a writer with a buffer has to flush then | `copy` is given two blocks and no stream, so it has nothing to flush |

### The runtime

| Here | Why |
|---|---|
| <a id="blocking-threads"></a>**Fewer blocking calls run at once than Tokio's 512:** about 150 with up to 16 cores. The others wait in line | A process keeps to a number of threads that fits its machine, and holds some back so that files never wait behind these calls. [How many](limits.md#blocking-calls-that-wait-for-each-other) |
| <a id="no-thread-to-be-had"></a>**If the system gives no thread for a blocking call, its task makes the call on its own core** after about 1 s, and says so on standard error | Waiting in line for a thread that may never come would hang |
| <a id="child-processes"></a>**Nothing kills a child process when its handle goes** | There are no destructors. Write a `defer` |
| <a id="platforms"></a>**Without Linux on x86-64 every task is a thread** | [Limits](limits.md#linux-on-x86-64-only) |

## The same as in Tokio

These are often taken for differences:

- <a id="tasks-move"></a>**Tasks move between cores,** also after they have run. So data that two tasks share needs a lock or an atomic, and a timer beside a computation fires on another core.
- <a id="spinning"></a>**A loop that spins until another task acts** works with two or more cores, and never ends with one.
- <a id="cancelled-stays-ready"></a>**The arm of a cancelled token is ready on every wait.** Turn it off, or leave the loop.
- <a id="arms-that-go"></a>**An arm that is removed hands on a wake** that its select had not seen.
- <a id="failure-of-all"></a>**`all { }` raises the failure that came first,** and not the `Cancelled` of the arms it cut. With an unpatched compiler it may raise the `Cancelled`: there, put the arm whose
  failure matters first.
- <a id="rwlock-readers"></a>**Readers of `myaku.RwLock` run at the same time,** and may wait.
- <a id="dns-and-deadlines"></a>**A name lookup under a deadline returns when the deadline passes.** With a thread per task it does not.
- <a id="metrics"></a>**There are runtime metrics and a list of all tasks:** [looking inside](guide/14-looking-inside.md). No public function is a stub.
- <a id="connect-on-a-blocking-socket"></a>**Connecting a socket holds no core,** also one in blocking mode, and a cancel ends it.

## Left out, and why

| Left out | Why | Instead |
|---|---|---|
| <a id="no-preemption"></a>Interrupting a computation | The compiler marks no places where it would be safe | [`checkpoint`, `blocking`](limits.md#a-computation-is-not-interrupted) |
| <a id="no-growing-stacks"></a>Stacks that grow, or tasks without a stack | Both need a large change to the compiler: a map of every frame, or every waiting function turned into a state machine | `on_stack`, `stack_kib` |
| <a id="no-stored-closures"></a>A set in which every task has a body of its own | Blood cannot store a block of code in a value | One body for the set, and an `enum` of jobs |
| <a id="cancel-only-where-it-may-fail"></a>A cancel that ends a function which cannot fail | A failure must be in the signature. The word would go, the danger would stay | The forms that end in `_cancel` |
| <a id="race-and-with-timeout"></a>Blood's own `race` and `with_timeout` without lost items | They run the block as a task of its own, and an item that a losing task has received is gone with it | Receive under `myaku.time.deadline`, or in a select |
| <a id="no-place-kept-by-an-arm"></a>Arms that keep a place in line for a permit or for room | It would add bookkeeping to every select for a case that `acquire` and `reserve` cover | A task that waits with `acquire` or `reserve` |
| <a id="no-reader-traits"></a>`AsyncRead`, `AsyncWrite`, `BufReader` | A method of a trait cannot say what it needs from its surroundings, such as sockets | `myaku.io` takes blocks that read and write; `FrameReader` has a buffer |
| <a id="no-block-in-place"></a>`block_in_place` | The core would need a second thread to go on | `std.tasks.blocking` |
| <a id="no-detached-tasks"></a>Detached tasks | See [tasks](#no-detached-task) | A set opened near `main` |
| <a id="one-runtime"></a>Several runtimes in a process, and a handle to one | Nothing needed them so far | One runtime, for the whole life of the process |
| <a id="no-delay-queue"></a>A delay queue | The same | A select with one timer, set to the nearest of your times |
| <a id="no-priorities"></a>Task priorities | Tokio has none either | Arm order in a select |
| <a id="no-wake-from-c"></a>A handle with which a C thread completes a task's wait | The same | A block in `std.tasks.blocking`, which may use channels |
| <a id="no-model-checker"></a>A model checker such as loom, and a race detector | There is none for Blood | Task orders from a seed: [testing](guide/11-testing.md) |
| <a id="no-cheap-tasks-elsewhere"></a>Cheap tasks on arm64 and macOS | Not written, and there was no such machine to test on | A thread per task |
