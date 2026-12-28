# A worker loop

**One task owns the state, and everything else sends to it.** Nothing is locked, and nothing waits inside a handler. This page puts
[select](05-select.md), [queues](06-queues.md), [task sets](02-task-sets.md) and [shutdown](13-shutdown.md) together.

## Example

A worker adds numbers. It saves its total in the background, at most once per 20 ms, and answers questions meanwhile.

```blood
/// What others may ask of the worker.
pub linear enum Command {
    Add(u64),
    /// Carries the handle for the answer.
    Total(myaku.oneshot.Sender<u64>),
}
```

```blood
/// The state. Only the loop touches it, so nothing is locked.
struct Worker {
    total: u64 = 0,
    /// When the next save is due. `.None` if everything is saved, or is being saved.
    save_at: Option<u64> = .None,
    saving: bool = false,
    saves: u64 = 0,
    stopping: bool = false,
    /// The queue is closed and empty.
    drained: bool = false,
}
```

```blood
/// The loop. Returns how many saves there were.
fn run(stop: myaku.Cancel, commands: myaku.queue.Rx<Command>, saves: myaku.task.Keyed<str, u64, ()>) -> u64 needs { std.sys.Poll } fails { std.tasks.Cancelled } {
    let w = Worker {}
    let sel = myaku.Select.new()
    defer myaku.Select.close(move sel)
    // Made once. The order is the priority.
    let stopped = stop.arm(mut sel)
    let saved = saves.arm(mut sel)
    let command = commands.arm(mut sel)
    let save_due = sel.timer()

    loop {
        // The guards, all in one place and set anew on every turn from the state.
        sel.enable(stopped, !w.stopping)
        sel.enable(saved, w.saving)
        sel.enable(command, !w.drained)
        sel.timer_at(save_due, if w.saving { .None } else { w.save_at })
        if w.drained && !w.saving && w.save_at is .None { return w.saves }

        let hit = sel.wait()?
        if hit == stopped {
            w.stopping = true
            // Senders fail from here on. What they had sent still arrives.
            commands.close_sending()
        } else if hit == saved {
            let _: Option<(str, std.tasks.TaskEnd<()>)> = try saves.next()
            w.saving = false
            w.saves += 1
        } else if hit == command {
            on_command(mut w, commands)
        } else if hit == save_due {
            w.saving = saves.start("save", w.total) is .Ok(_)
            // A save that found no room to start stays due, and is tried again.
            w.save_at = if w.saving { .None } else { save_time() }
        } else {
            sel.unhandled(hit)
        }
    }
}
```

A handler changes the state and returns. It never waits:

```blood
/// When a change of now is saved at the latest.
fn save_time() -> Option<u64> { .Some(myaku.time.Deadline.after(std.time.millis(20)).ns()) }

/// Takes one command, without a wait: the arm has said that there is one, or that there will be none.
fn on_command(mut w: Worker, commands: myaku.queue.Rx<Command>) {
    let next = commands.try_recv() catch { myaku.Closed { .. } => { w.drained = true; return } }
    match move next {
        .Some(.Add(n)) => {
            w.total += n
            // The first change sets the timer. Later ones share its save.
            if w.save_at is .None { w.save_at = save_time() }
        },
        .Some(.Total(reply)) => { let _ = reply.send(w.total) },
        // Look again on the next turn.
        .None => (),
    }
}
```

The program sends 100 changes and a question, one more change of 10, and stops the worker right behind it.
[`18_worker.blood`](examples/18_worker.blood) prints:

```text
asked for the total: 100
on disk after the stop: 110
fewer saves than changes: true
```

The last change is on the disk although the stop came right after it.

## How it is built

1. **Arms once, guards on every turn.** The guards are computed from the state, in one place at the head of the loop. No handler turns
   an arm on or off, so none can forget to.
2. **A guard keeps its arm quiet, and loses nothing.** While a save runs, `save_due` is off. A change that comes meanwhile sets its time, and
   the timer wins once the save has ended.
3. **Slow work is a task, and its end is an arm.** The loop goes on. A wait inside a handler would hold up every other arm.
4. **The stop only closes the queue.** The loop ends when the state says that nothing is left: no command, no save under way, none
   due. So there is one way out, and it is the same for a stop and for senders that left.
5. **The stop is the first arm.** A busy queue cannot hold it up.
6. **`unhandled` ends the chain.** An arm that somebody adds and forgets is found on its first win.

## Variations

- **A larger loop,** with 13 arms and ten guards, is in [`examples/worker_loop`](../../examples/worker_loop).
- **Only one result and no name:** `myaku.task.work` makes the arm for a single piece of work. [Task sets](02-task-sets.md#example-work-as-an-arm-of-a-select) has
  an example.
- **A pause:** a `bool` in the state, and one more condition in the guard of `command`. Its items stay queued, and senders wait once the queue is full.
- **To test it,** stop the clock: [Testing](11-testing.md). The 20 ms then take no time.
- **A handler that computes for long** goes through [`blocking`](10-blocking-calls.md), in a task of its own.

## If you know Tokio

| Tokio | Here |
|---|---|
| `loop { select! { biased; ... } }` | One `Select` outside the loop, `wait()` inside |
| `, if !saving` behind a branch | `sel.enable(arm, !saving)` at the head |
| `Pin<&mut Sleep>` and `reset` | `sel.timer_at(arm, when)` |
| `JoinSet::join_next()` as a branch | `Keyed.arm`, then `next()` |
| A branch that must be cancel-safe | Not a question: a losing arm has taken nothing |
