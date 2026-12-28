# Shutdown

**A program ends well in four steps:** take no more work, tell the tasks, wait up to a limit, and say who did not make it.

## Example

A server with a session and a save that must not be cut. First the wait for the signal:

```blood
/// Waits until the process is asked to stop. A cancel ends the wait too.
fn wait_for_stop(signals: std.sys.SignalWatcher) -> str needs { std.sys.Signals } {
    let got = std.sys.Signals.wait(signals, .None) catch { std.sys.IoError { .. } => return "cancelled" }
    match got { .Some(.Term) => "SIGTERM", .Some(.Int) => "Ctrl+C", _ => "another signal" }
}
```

It runs beside the server. A signal cancels one token:

```blood
/// Runs the server beside the wait for a signal.
fn serve_until_signal(signals: std.sys.SignalWatcher, log: std.sync.Sink<str>) needs { std.tasks.Tasks, std.sys.Poll, std.sys.Signals, std.sys.Process } {
    let stop = myaku.Cancel.new()
    scope {
        let server = fork { serve(stop, log) }
        ask_myself_to_stop()
        note(log, "stopping: ${wait_for_stop(signals)}")
        stop.cancel()
        server.join_ok()
    }
    stop.release()
}
```

```blood
/// Runs the tasks until `stop` is cancelled, and then ends them.
fn serve(stop: myaku.Cancel, log: std.sync.Sink<str>) needs { std.tasks.Tasks, std.sys.Poll } {
    let disk_ready = std.sync.Latch.new(1)
    let opts = myaku.task.SetOpts { keep_results: false }
    myaku.task.Keyed.run<str, str, (), ()>(opts, { move name => { if name == "save" { save(disk_ready, log) } else { session(name, log) } } }) { tasks =>
        for name in ["ann", "save"] { let _ = tasks.start(name, name.clone()) }
        let _ = try stop.wait()
        // Refuses new tasks, cancels all, and waits up to the limit. The answer is who still runs.
        let late = tasks.shutdown(std.time.millis(500))
        for name in late { note(log, "$name: still running after the limit") }
        // Leaving this block waits for the late ones as well. A program that must not wait ends its process here.
        disk_ready.count_down()
    }
    note(log, "all tasks have ended")
}
```

The session ends at its next wait. The save finishes what it began, because no cancel reaches into `shielded`:

```blood
/// A save that must not be cut. No cancel reaches a wait inside `shielded`.
fn save(disk_ready: std.sync.Latch, log: std.sync.Sink<str>) {
    std.tasks.shielded() { let _ = try disk_ready.wait_cancel() }
    note(log, "save: written")
}
```

[`13_shutdown.blood`](examples/13_shutdown.blood) prints this. It sends itself the signal:

```text
stopping: SIGTERM
ann: closed
save: still running after the limit
save: written
all tasks have ended
```

## The rules

1. **Open the signals first,** at the start of `main`. Until then, SIGTERM ends the process at once.
2. **`shutdown(limit)` does steps 1 to 3** for a set: it refuses new tasks, cancels all that run, and returns the ones that still run when the
   limit is over. `Keyed` answers with their keys, `std.tasks.TaskSet` with its own.
3. **The limit ends the wait, not the tasks.** Whoever opened the set still waits for them, because they may use what lives there. A program
   that must not wait says who is late and ends the process with `std.sys.Process.exit(code)`.
4. **For tasks that should finish by themselves,** start no more, call `wait_idle()` under a [`timeout`](04-deadlines.md), and then
   `shutdown` for the rest. `std.tasks.TaskSet` has `close()`, which refuses new tasks meanwhile. A `Keyed` has none: there it is up to
   you that nobody calls `start` any more.
5. **Close a queue from the reader's side with `close_sending()`.** Senders fail from then on, and what they had sent still arrives:
   [the worker loop](18-worker-loop.md) stops that way.
6. **Cleanup that waits needs `shielded` and a limit of its own.** Otherwise its first wait fails, or one dead peer holds up everything.
7. **Close the listener first.** Its accept loop is a task like any other: cancel its token before the token of the sessions if they may
   finish their work.

## If you know Tokio

| Tokio | Here |
|---|---|
| `signal::ctrl_c()`, `signal(SignalKind::terminate())` | `std.sys.Signals.open`, then `wait` |
| `CancellationToken` and `TaskTracker` | `myaku.Cancel` and a [set](02-task-sets.md) |
| `timeout(d, tracker.wait())` | `shutdown(d)`, which also names who is late |
| `Runtime::shutdown_timeout`, which leaves tasks behind | No counterpart: end the process |
| Dropping the runtime | Leaving the outermost block, which waits for all tasks |
