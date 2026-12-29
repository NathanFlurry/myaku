# Deadlines and timeouts

**`myaku.time.timeout(d) { ... }` runs its block here and now, and cuts its waits when `d` is over.** It starts no task. The
answer is `.Some` with what the block returned, or `.None`.

`timeout` counts from now. `deadline` takes a point in time, which several calls can share.

## Example

A queue holds two jobs. This reader takes one, and then computes for too long:

```blood
/// Receives one item, and computes past `late` before it returns.
fn receive_slowly(jobs: std.sync.Receiver<str>, late: myaku.time.Deadline) -> str needs { std.sys.Poll } {
    let job = myaku.queue.recv<str>(jobs) catch { myaku.Closed { .. } => "closed", std.tasks.Cancelled { .. } => "cut" }
    while !late.passed() {}
    job
}
```

Four deadlines, and what happens to the jobs:

```blood
fn four_deadlines(jobs: std.sync.Receiver<str>) -> Vec<str> needs { std.tasks.Tasks, std.sys.Poll } {
    let lines: Vec<str> = []

    // The deadline passes while the block computes. The block returned a value, so the value counts.
    let d = myaku.time.Deadline.after(std.time.millis(100))
    let got = myaku.time.deadline(d) { receive_slowly(jobs, d) }
    lines.push("late, but returned: ${show(got)}")

    // `d` has passed by now, so the block does not start and the next job stays in the queue.
    let got = myaku.time.deadline(d) { receive_slowly(jobs, d) }
    lines.push("too late to start: ${show(got)}, still queued: ${jobs.len()}")

    // Tokio's order: the work runs once, also after the deadline.
    let got = myaku.time.deadline_work_first(d) { jobs.try_recv().ok() ?? "empty" }
    lines.push("work first: ${show(got)}")

    // The queue is empty, so the wait is cut.
    let got = myaku.time.timeout(std.time.millis(10)) { receive_slowly(jobs, d) }
    lines.push("a wait was cut: ${show(got)}")
    lines
}
```

### Receive once

This block takes a job and then waits again. **The job is lost:**

```blood
/// Takes a job, and then waits for a second one that does not come. It returns the first job.
fn receive_twice(jobs: std.sync.Receiver<str>) -> str needs { std.sys.Poll } {
    let first = myaku.queue.recv<str>(jobs) catch { myaku.Closed { .. } => "closed", std.tasks.Cancelled { .. } => "cut" }
    let _: Option<str> = try myaku.queue.recv<str>(jobs)
    first
}
```

```blood
/// The deadline cuts the second wait. So the answer is `.None`, though the block returned the job, and the job is gone.
fn loses_a_job(jobs: std.sync.Receiver<str>) -> str needs { std.sys.Poll } {
    let got = myaku.time.timeout(std.time.millis(10)) { receive_twice(jobs) }
    "received twice: ${show(got)}, still queued: ${jobs.len()}"
}
```

### Retry

A retry fits inside, so the limit holds for all attempts together:

```blood
/// Up to five attempts with growing pauses, all of them under one deadline.
fn ask(limit: std.time.Duration) -> str needs { std.tasks.Tasks } {
    let pauses = myaku.time.Backoff { base: std.time.millis(1), cap: std.time.millis(20), tries: 5, jitter_seed: 1 }
    let got = myaku.time.timeout(limit) {
        myaku.time.retry<str, str>(pauses) { attempt => call_server(attempt) } catch { std.tasks.Cancelled { .. } => .Err("cut") }
    }
    match got { .Some(.Ok(text)) => text.clone(), .Some(.Err(why)) => why.clone(), .None => "too late" }
}
```

[`04_deadlines.blood`](examples/04_deadlines.blood) prints:

```text
late, but returned: job 1
too late to start: nothing, still queued: 1
work first: job 2
a wait was cut: nothing
received twice: nothing, still queued: 0
answer on attempt 2
```

## The rules

1. **A value that the block returned counts, however late,** unless the deadline cut a wait inside the block, or the block asked `std.tasks.scope_cancelled()` and got `true`. So an item that
   the block received is in the answer and is not lost.
2. **Receive once per block.** What the block took *before* a later wait was cut is not in the answer. For more than one item,
   put them into a buffer outside the block.
3. **A deadline that has passed does not start the block.** Nothing is taken then.
4. **Handle `std.tasks.Cancelled` inside the block.** A failure that the block lets out leaves `timeout` as well, so a caller would
   see `Cancelled` where it wanted `.None`.
5. **Only waits are cut.** A block that computes runs to its end, and `timeout` returns then. So does one that waits in
   `Lock.with`. [What a cancel ends](03-cancel.md#what-a-cancel-ends) holds for deadlines too.

| Call | Starts when it is too late | A late value |
|---|---|---|
| `timeout`, `deadline` | No | Counts |
| `deadline_work_first` | Yes, its waits are cut | Counts |
| `deadline_strict` | Yes, its waits are cut | **Is dropped.** Do not receive in it |

## Ticks and pauses

- **`Interval.every(period, missed)`** ticks: the first `tick()` returns at once, the later ones a period apart. `missed` says what
  follows a late tick.
- **`sleep_until(deadline)`** and `std.tasks.sleep(duration)` pause.
- **In a loop with a select,** make a timer arm once and set it on every turn: [Select](05-select.md).

## If you know Tokio

| Tokio | Here |
|---|---|
| `timeout(d, fut).await` gives `Err(Elapsed)` | `timeout(d) { }` gives `.None` |
| Work is polled once even if the time is up | `deadline_work_first`; `timeout` and `deadline` do not start it |
| A finished value wins over the timer | The same |
| `interval`, `MissedTickBehavior` | `Interval`, `Missed` |
| `time::pause`, `advance` | `myaku.testkit`, in tests on cheap tasks |
