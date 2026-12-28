# Waiting on many things: `Select`

**A select is a set of waits that you make once and use on every turn.** An arm is a wait, never code: the arm that wins tells you where to
look, and the arms that lose keep what they have. A queue item stays queued, a timer stays set.

## Example

One loop over a stop token, a queue of control words, a queue of data and a timer:

```blood
/// Runs until both queues are empty after a stop. Returns one word per turn.
fn run(stop: myaku.Cancel, control: std.sync.Receiver<str>, data: std.sync.Receiver<str>) -> Vec<str> needs { std.sys.Poll } fails { std.tasks.Cancelled } {
    let log: Vec<str> = []
    let sel = myaku.Select.new()
    defer myaku.Select.close(move sel)
    // Made once, before the loop. Of several ready arms the one added first wins, also after a sleep.
    let stopped = stop.arm(mut sel)
    let control_arm = sel.recv<str>(control)
    let data_arm = sel.recv<str>(data)
    let idle = sel.timer()
    defer { let _ = sel.drop_recv<str>(move control_arm); let _ = sel.drop_recv<str>(move data_arm) }

    let paused = false
    let stopping = false
    loop {
        // The guards. A queue whose arm is off keeps its items.
        sel.enable(data_arm.arm(), !paused)
        sel.set_timer(idle, myaku.time.Deadline.after(std.time.millis(20)).ns())

        let hit = sel.wait()?
        if hit == stopped {
            log.push("stop")
            stopping = true
            // A cancelled token stays cancelled, so its arm would win every wait from here on.
            sel.enable(stopped, false)
        } else if hit == control_arm.arm() {
            let word = sel.take<str>(control_arm).ok() ?? "nothing"
            log.push(word.clone())
            paused = word == "pause"
        } else if hit == data_arm.arm() {
            log.push(sel.take<str>(data_arm).ok() ?? "nothing")
        } else if hit == idle {
            log.push("idle")
            if stopping { return log }
            // Nothing came for 20 ms. Go on with the data, and stop after it.
            paused = false
            stop.cancel()
        } else {
            sel.unhandled(hit)
        }
    }
}
```

Before it starts, `a` and `b` lie in the data queue, and `hello` and `pause` in the control queue.
[`05_priorities.blood`](examples/05_priorities.blood) prints one word per turn:

```text
hello, pause, idle, stop, a, b, idle
```

- `hello` and `pause` come first, though the data was sent before them: their arm was added earlier.
- After `pause` the data arm is off. Its items wait, and the timer wins.
- That turn cancels the token and turns the data on again. Both are ready now, and `stop` was added first.
- The token stays cancelled, so its arm goes off after the first win. Without that line, `stop` would win for ever.

## The rules

1. **Arm order is priority.** When several arms are ready, the one added first wins. That holds after a sleep too: whatever
   woke the select, it looks at all arms again, in order. **One exception:** a queue arm that ended the sleep is returned even if
   an earlier arm became ready meanwhile, because its item may have left the queue already. The earlier arm wins the next wait.
2. **An arm for a lasting state is ready on every wait while the state holds.** Cancelled, closed, answered, an open gate, free
   permits, something to read. A loop that goes on after such a win turns the arm off with `enable`, or it never sleeps again.
3. **A win means "look".** Another task may have been faster. `take` then answers `.Err(Empty)`: wait again. `.Err(Closed)`
   means that the queue is closed and empty.
4. **An arm that is off keeps its state.** `enable(arm, false)` is the guard. What arrives meanwhile shows once the arm is
   on again.
5. **Make and bind arms before the loop.** Every `attach` adds a binding that stays until the arm is gone.
6. **End the chain with `unhandled(hit)`.** It traps with the arm's number if you added an arm and forgot to handle it.

A busy arm can starve the ones after it. `wait_fair` starts each turn one arm later, and `wait_random` starts at an arm picked with a
seed.

## What can be an arm

| Arm | Made with |
|---|---|
| A std queue, by its receiver | `sel.recv`, read with `sel.take`, given back with `sel.drop_recv` |
| A timer | `sel.timer`, then `set_timer`, `timer_at` or `clear_timer` |
| A socket | `sel.io` |
| A token, a gate, a semaphore, a watch, a broadcast, a pipe, a oneshot, a Myaku queue, running work | Its own `arm` |
| A signal from anywhere | `sel.signal`, fired through `sel.signal_of` |

To fix the priority of an arm before the thing it waits for exists, make it with `sel.signal()` and bind it later with
`attach`. Such an arm may win once more after its state has ended.

An arm made with `arm` can take more bindings too: a `Notify`, the changes of a watch, or a signal of your own. It wins for each of
them, and may then also win once more after its own state has ended.

## If you know Tokio

| Tokio | Here |
|---|---|
| Picks a random ready branch; `biased;` for order | Order is the default; `wait_random` for Tokio's rule |
| `, if cond` | `sel.enable(arm, cond)` |
| Runs the branch that won with its value | Names the arm; you take the value |
| Futures of the branches that lost are dropped | Nothing is dropped, so nothing in a losing arm has to be cancel-safe |
| A pinned future across turns | [`myaku.task.work`](02-task-sets.md#example-work-as-an-arm-of-a-select) |
