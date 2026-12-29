# Blocking calls and long computations

**A task gives its core to another task only when it waits.** Two kinds of code never do: a C call that blocks its thread, and a
loop that only computes. On one core, everything else stands still meanwhile. On several, other cores take over the tasks
and timers that wait there, but one core is gone.

| You have | Use | What it does |
|---|---|---|
| A C library call, or a computation you cannot change | `std.tasks.blocking() { }` | Runs the block on a helper thread. This task waits |
| The same, not worth starting after a cancel | `std.tasks.blocking_cancel() { }` | Fails `Cancelled` if no helper has taken the call yet |
| A loop of your own | `std.tasks.checkpoint()?` in the loop | Gives other tasks a turn, and fails once the scope is cancelled |
| A file, a name lookup, a child process of `std.sys` | Nothing | It leaves the core by itself |

## Example

```blood
/// Decodes on a helper thread. This task waits meanwhile, and the ticker beside it goes on, also on one core.
fn decode_beside_a_ticker(stop: myaku.Cancel) -> str needs { std.tasks.Tasks } {
    let ticks = std.sync.Atomic.new<u64>(0)
    scope {
        let ticker = fork { let _ = stop.scope() { tick(ticks) } }
        let image = std.tasks.blocking() { decode_image(200) }
        let ticked = ticks.load(std.sync.Ordering.SeqCst) > 0
        stop.cancel()
        ticker.join_ok()
        "$image, ticked meanwhile: $ticked"
    }
}
```

A loop needs no other thread, only a place where it can be interrupted:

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

A deadline cuts that loop. It does not cut a call that a helper thread has begun:

```blood
/// The call has begun, so the deadline does not end it. Its answer counts.
fn decode_too_long() -> str needs { std.tasks.Tasks } {
    let got = myaku.time.timeout(std.time.millis(10)) { std.tasks.blocking() { decode_image(50) } }
    match got { .Some(image) => "late, but ${image}", .None => "cut" }
}
```

```blood
/// Asks for the call in a scope that is cancelled already, so it is never made. `blocking` would make it.
fn decode_after_a_stop() -> str needs { std.tasks.Tasks } {
    let stop = myaku.Cancel.new()
    defer myaku.Cancel.release(move stop)
    let answer = "not asked"
    let _ = stop.scope() {
        stop.cancel()
        answer = match try std.tasks.blocking_cancel() { decode_image(50) } { .Ok(image) => image.clone(), .Err(_) => "not begun" }
    }
    answer
}
```

[`10_thumbnails.blood`](examples/10_thumbnails.blood) prints:

```text
decoded, ticked meanwhile: true
the sum is 4500
too many numbers
late, but decoded
not begun
```

The third line is `add_up` over all numbers there are, with a limit of 20 ms.

## The rules

1. **A call that has begun runs to its end.** Neither a cancel nor a deadline stops it, and its answer counts. Give the C call
   a timeout of its own if it has one.
2. **The block may read what lives around it.** The task that called waits for it, so the block may borrow.
3. **With up to 16 cores about 150 calls run at once,** with more cores more, and never more than 512: [how many](../limits.md#blocking-calls-that-wait-for-each-other).
   `BLOOD_BLOCKING_THREADS` can lower the number. Past it, calls wait in line, and only their own tasks
   wait. After 1 s in line a message appears on standard error.
4. **A block must not wait for another blocking call.** Once every helper waits like that, none is left to make the call.
   For the same reason, do not put a loop that runs for as long as the program into `blocking`.
5. **If the system gives no thread,** the task makes the call itself, on its core, and says so on standard error.
   `runtime_stats().calls_on_scheduler` counts these.
6. **`checkpoint` is cheap enough for an inner loop.** It gives way once every so many calls. `std.tasks.fiber_yield()` always does, and does not
   look for a cancel.
7. **A C library that keeps something per thread** needs `std.tasks.pinned() { }` around calls with a wait between them. A task may
   go on on another thread after a wait.

Files, name lookups and `blocking` have separate helper threads, so slow calls of yours do not hold up files.

## If you know Tokio

| Tokio | Here |
|---|---|
| `spawn_blocking(f).await` | `std.tasks.blocking() { }` |
| `spawn_blocking` without the `.await` | `fork { std.tasks.blocking() { } }`, and `join` it in the same scope |
| `block_in_place` | `std.tasks.blocking() { }` |
| `max_blocking_threads(n)` | `BLOOD_BLOCKING_THREADS=n`, if the machine allows as many |
| `Handle::block_on` inside a blocking call | Open a `scope { }` in the block, and wait there |
| `yield_now().await` | `std.tasks.fiber_yield()` |
| `coop::consume_budget().await` | `std.tasks.checkpoint()?` |
