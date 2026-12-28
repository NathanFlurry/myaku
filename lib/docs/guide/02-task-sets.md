# Task sets

**A set owns tasks that outlive the function that starts them.** Whoever opens the set writes what its tasks do, once.
Anyone who holds the set starts a task by moving a value in. When the owner leaves, the set cancels what still runs and
waits for it.

| You want | Use |
|---|---|
| One task per connection, by the thousand | `std.tasks.TaskSet` |
| Tasks with names, one per name | `myaku.task.Keyed` |
| A call that runs while you go on selecting | `myaku.task.WorkSet` and `myaku.task.work` |
| One task per item, and all the results | `myaku.task.all` |

## Example: rooms by name

```blood
/// One room: open for `ms`, then it answers how long that was.
fn room(ms: i64) -> i64 needs { std.tasks.Tasks } {
    // A cancel cuts the sleep. The room still leaves in its own way.
    let _ = try std.tasks.sleep(std.time.millis(ms))
    ms
}
```

```blood
/// Opens four rooms under three names, closes one, and tells how each ended.
fn manage(rooms: myaku.task.Keyed<str, i64, i64>) -> Vec<str> needs { std.sys.Poll } {
    let _ = rooms.start("garden", 5)
    let _ = rooms.start("lobby", 60_000)
    // The name is taken, so the first lobby is cancelled.
    let _ = rooms.start("lobby", 30)
    let _ = rooms.start("attic", 60_000)
    let _ = rooms.cancel("attic")
    let lines: Vec<str> = []
    loop {
        // Fails `Closed` once no room is open and every end was taken.
        let (name, end) = rooms.next() catch { _ => break }
        match end {
            .Finished(ms) => lines.push("$name: finished after $ms ms"),
            _ => lines.push("$name: closed"),
        }
    }
    lines.sort()
    lines
}
```

```blood
/// The body that every room runs is written once, here. Leaving the second block closes the rooms that are
/// still open and waits for them.
fn run_rooms() -> Vec<str> needs { std.tasks.Tasks, std.sys.Poll } {
    myaku.task.Keyed.run<str, i64, i64, Vec<str>>(myaku.task.SetOpts {}, { move ms: i64 => room(ms) }) { rooms => manage(rooms) }
}
```

[`02_rooms.blood`](examples/02_rooms.blood) prints:

```text
attic: closed
garden: finished after 5 ms
lobby: finished after 30 ms
sizes: 3 5 7
```

The last line comes from `myaku.task.all`, which keeps the order of the items.

## Example: work as an arm of a select

Tokio keeps a pinned future across the turns of a `select!`. Here the call is a task, and its end is an
[arm](05-select.md):

```blood
/// Starts the save and counts ticks until it ends.
fn save_and_tick(saves: myaku.task.WorkSet<str, u64>) -> (u64, u64) needs { std.sys.Poll } {
    let sel = myaku.Select.new()
    defer myaku.Select.close(move sel)
    let tick = sel.timer()
    let every = myaku.time.Interval.every(std.time.millis(5), myaku.time.Missed.Skip)
    let started = myaku.task.work<str, u64>(saves, "the whole page", mut sel)
    let .Ok(running) = move started else { return (0, 0) }
    let ticks: u64 = 0
    loop {
        sel.set_timer(tick, every.due_ns())
        let hit = sel.wait() catch { std.tasks.Cancelled { .. } => break }
        if hit == running.arm() { break }
        let _ = every.fired()
        ticks += 1
    }
    match running.finish() { .Finished(bytes) => (bytes, ticks), _ => (0, ticks) }
}
```

[`02_save.blood`](examples/02_save.blood) prints:

```text
saved 14 bytes, ticked meanwhile: true
```

A `Work` has to end in `finish()`, or the program does not compile. `finish` cancels work that still runs and waits for its
cleanup.

## The rules

1. **A value that a task returned counts.** A task whose body returned before the cancel cut one of its waits ends as `Finished`,
   also if the cancel came first. `Cancelled` means that a wait was cut, or that the body asked and was told.
2. **A task that was cancelled before it began still runs its body.** The value that was moved in may be one that has to be
   given up, and only the body can do that. Its first wait fails. For a body that computes first, take
   `std.tasks.TaskSet.run_or_return`.
3. **`start` can refuse.** It then hands the value back in `.Err`, so a socket is not lost.
4. **Take the ends, or turn them off.** `Keyed` keeps the end of every task until `next` takes it. In a set that lives as long as the
   server, open it with `myaku.task.SetOpts { keep_results: false }`. `std.tasks.TaskSet` is the other way round: it keeps none unless
   you say `keep_results: true`.
5. **A task that ignores its cancel holds up the owner.** `shutdown(limit)` cancels all tasks, waits up to the limit, and
   names the ones that still run.

## If you know Tokio

| Tokio | Here |
|---|---|
| `JoinSet` | `std.tasks.TaskSet`, with `keep_results: true` and `done()` |
| `JoinMap` | `myaku.task.Keyed` |
| `TaskTracker` | `std.tasks.TaskSet`; `close()` refuses later starts, `wait_idle()` waits |
| Dropping the set aborts its tasks and returns | Leaving the block cancels them **and waits until they have ended** |
| `join_all` | `myaku.task.all` |
