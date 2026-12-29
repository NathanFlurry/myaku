# Stopping work: `Cancel`

**A cancelled task is told, not removed.** The wait it is in fails with `std.tasks.Cancelled`. The task runs its own
cleanup and returns, and whoever opened its scope waits until it has.

Blood cancels a whole scope. `myaku.Cancel` is a token for the rest: a value to store, hand to other tasks, wait for in a
select, and split into children.

## Example

A server runs two sessions. It stops the first one alone. Then it stops itself, and the second goes with it.

```blood
/// Runs a session under a token, which cuts the waits inside the block.
fn session(stop: myaku.Cancel, id: u64, began: std.sync.Latch, log: std.sync.Sink<str>) needs { std.tasks.Tasks } {
    let ended = stop.scope() { work(id, began, log) }
    if ended is .None { note(log, "session $id: stopped") }
}
```

The work sees the cancel as a failed `sleep`:

```blood
/// Works until something stops it. The failed `sleep` is how the task learns of it.
fn work(id: u64, began: std.sync.Latch, log: std.sync.Sink<str>) needs { std.tasks.Tasks } {
    defer note(log, "session $id: connection closed")
    began.count_down()
    loop { std.tasks.sleep(std.time.millis(5)) catch { std.tasks.Cancelled { .. } => break } }
    say_goodbye(id, log)
}
```

```blood
/// Cleanup that waits. This sleep would fail at once in a cancelled task, so it runs in a shield. It has a
/// limit of its own, so that a dead peer cannot hold up the shutdown.
fn say_goodbye(id: u64, log: std.sync.Sink<str>) needs { std.tasks.Tasks } {
    let sent = std.tasks.shielded() {
        myaku.time.timeout(std.time.seconds(5)) { (try std.tasks.sleep(std.time.millis(1))) is .Ok(_) }
    }
    if sent == .Some(true) { note(log, "session $id: goodbye sent") } else { note(log, "session $id: gave up on goodbye") }
}
```

```blood
fn serve(log: std.sync.Sink<str>) needs { std.tasks.Tasks } {
    let server = myaku.Cancel.new()
    defer myaku.Cancel.release(move server)
    let first = server.child()
    defer myaku.Cancel.release(move first)
    let second = server.child()
    defer myaku.Cancel.release(move second)
    let began = std.sync.Latch.new(2)
    scope {
        let a = fork { session(first, 1, began, log) }
        let b = fork { session(second, 2, began, log) }
        // A session whose token is cancelled before it begins does not begin at all.
        began.wait()
        first.cancel()
        a.join_ok()
        note(log, "server: stopping, session 2 runs: ${!second.is_cancelled()}")
        server.cancel()
        b.join_ok()
    }
}
```

What if the block has its answer when the cancel comes? Then the answer counts:

```blood
/// Cancels a token and then returns a value from under it.
fn answer_after_the_cancel(stop: myaku.Cancel) -> str {
    let got = stop.scope() {
        stop.cancel()
        "42"
    }
    match got { .Some(v) => "the block answered $v", .None => "the block did not start" }
}
```

[`03_sessions.blood`](examples/03_sessions.blood) prints:

```text
session 1: goodbye sent
session 1: connection closed
session 1: stopped
server: stopping, session 2 runs: true
session 2: goodbye sent
session 2: connection closed
session 2: stopped
the block answered 42
the block did not start
```

The last two lines are two calls with the same token. In the second it is cancelled before the block starts.

## The rules

1. **A value that the block returned counts, unless the cancel cut a wait inside the block, or the block asked `std.tasks.scope_cancelled()` and got `true`.** Then `scope` answers `.None`, also if
   the block caught the failure, and what the block took before is gone. So **receive once per block**: [an example](04-deadlines.md#receive-once).
   `scope` also answers `.None` if the cancel came before the block started. `scope_cut` says which of these it was, and
   `scope_strict` drops a late value.
2. **A cancel stays.** Every later wait of the task that a cancel ends fails at once, also after the first failure was
   caught. So clean up and return. The token's [arm](05-select.md) is ready on every wait from then on too.
3. **Look first, then take.** A wait of Myaku that starts in a cancelled scope fails and takes nothing, even if an item is there. One
   that was handed an item returns it, and the next wait fails.
4. **`defer` runs on the way out,** because the function leaves through an ordinary failure. A trap skips it.
5. **Cleanup that has to wait goes into `std.tasks.shielded() { }`,** with a limit of its own.
6. **A loop that never waits is not stopped.** Call `std.tasks.checkpoint()?` in it.

## What a cancel ends

**Not every wait.** Where a wait cannot fail, the task goes on waiting. The usual ones are here, and [every wait of the library](../cancel-table.md) has a page of its own:

| Wait | In a cancelled scope |
|---|---|
| `std.tasks.sleep`, and every wait of Myaku with `std.tasks.Cancelled` in its signature | Fails `Cancelled` |
| `Lock.with`, `RwLock.read`, `RwLock.write`, `Work.finish` | Goes on waiting, so that cleanup can use them. `with_cancel`, `read_cancel` and `write_cancel` fail |
| `oneshot.Receiver.recv` | Returns an answer that is there, else fails `Cancelled` |
| `recv` of a std channel | Hands out what is queued, then fails `ChannelClosed`, though the queue is open. `recv_cancel` and `myaku.queue.recv` fail `Cancelled` |
| `wait` of a `std.sync.Latch` | Goes on waiting. `wait_cancel` fails `Cancelled` |
| A socket of `std.sys` | Fails with an `IoError` whose `is_cancelled()` is true |
| `std.tasks.blocking() { }` | The call runs to its end; the next wait fails |
| `join`, the end of a scope, `myaku.task.all`, a `shutdown` | Goes on waiting, because the tasks clean up |

## Handles

- **`child()`** is cancelled with its parent, and leaves the parent alone.
- **`share()`** is another handle to the same token. Every handle ends in `release()`, which does not cancel.
- **`wait()`** returns once the token is cancelled. **`arm()`** is the same for a select.
- **`myaku.Gate`** is a flag that can also go back: `open`, `shut`, and `pass` to wait until it is open.

## If you know Tokio

- **This is not Tokio's drop.** Tokio drops a cancelled future where it stands. Here the task wakes, runs its own code, and may
  wait while it does.
- `Cancel` is `CancellationToken`, `child` is `child_token`, and `wait` is `cancelled()`. `scope` stands for
  `run_until_cancelled`. For a drop guard, write `defer stop.cancel()`.
