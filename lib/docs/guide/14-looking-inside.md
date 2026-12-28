# Looking inside a running program

Three questions come up when a program with many tasks is slow or stuck, and each has a tool:

| Question | Ask |
|---|---|
| How many tasks are there, and what does each wait for? | `std.tasks.dump_tasks()`, or Ctrl+\ after `dump_on_signal()` |
| Is the program busy, and with what? | `std.tasks.runtime_stats()` |
| Does a task hold its core for too long? | The line that the runtime writes by itself, and the histograms of `measure_times(true)` |

All of it is about cheap tasks. A thread per task reads 0 everywhere.

## Example

One line for a metrics page:

```blood
/// What a metrics page would show.
fn metrics() -> str {
    let now = std.tasks.runtime_stats()
    let ready: u64 = 0
    let stalls: u64 = 0
    for s in now.schedulers { ready += s.ready; stalls += s.stalls }
    let queued: u64 = 0
    for h in now.helpers { queued += h.queued }
    "alive=${now.alive} waiting=${now.parked} ready=$ready stalls=$stalls helper_queue=$queued"
}
```

```blood
/// Starts `n` tasks that wait, and looks at them.
fn look(n: u64) -> (bool, bool) needs { std.tasks.Tasks, std.sys.Poll, std.sys.Stdio } {
    let go = std.sync.Latch.new(1)
    let began = std.sync.Latch.new(n)
    std.tasks.TaskSet.run<u64, (), (bool, bool)>(.{}, { move _ => { began.count_down(); go.wait() } }) { set =>
        // From here on the runtime reads the clock at every switch, to fill the two histograms.
        std.tasks.measure_times(true)
        let start = set.spawner()
        for i in 0..n { let _ = start.start(i) }
        start.release()
        began.wait()
        let _ = try std.tasks.sleep(std.time.millis(20))

        let now = std.tasks.runtime_stats()
        // Every task that has not ended, on standard error, with what it waits for.
        std.tasks.dump_tasks()
        std.sys.Stdio.eprintln(metrics())
        go.count_down()
        set.close()
        let _ = try set.wait_idle()
        // Nine of ten turns were shorter than this.
        let short = now.turns.below_ns(90) < 100_000_000
        (now.alive >= n && now.parked >= n, now.turns.total() > 0 && short)
    }
}
```

A number that follows the work into every task it starts, for logs:

```blood
/// Every task started under `with_local` has the value too, without a parameter.
fn handle(request: std.tasks.LocalKey) -> Vec<str> needs { std.tasks.Tasks } {
    std.tasks.with_local(request, 42) {
        scope {
            let user = fork { request_line(request, "read the user") }
            let page = fork { request_line(request, "drew the page") }
            [user.join_ok(), page.join_ok()]
        }
    }
}
```

[`14_look_inside.blood`](examples/14_look_inside.blood) prints:

```text
100 waiting tasks seen: true
turns measured: true
[request 42] read the user
[request 42] drew the page
```

## The list of tasks

`dump_tasks()` writes one line for each task to standard error. This one sleeps:

```text
task 68531473999 on thread 139967481526640 waits for a word at 0x7f4cb4e4f864 for 23 ms, 29875 us left, stack 256 KiB (1248 bytes used), started in app.main, at std.tasks.sleep < app.main
```

- **In a program that is stuck, read the last part.** It says where the task stands, innermost call first.
- **For names, build with `--symbols`.** Otherwise a release build gives offsets such as `+0x93950`.
- **`dump_on_signal()`** has a SIGQUIT (Ctrl+\\, `kill -QUIT`) write the list. The program goes on. The call answers `false` if the program handles that
  signal itself.

## A task that holds its core

If a task keeps a core for 100 ms while something waits there, one line appears on standard error, without any setting:

```text
blood: task 139967429802496 has kept its thread for 100 ms, started in app.main: 0 tasks ready, 1 timer overdue
```

The remedy is on the page about [blocking calls](10-blocking-calls.md).

## The counters

| In `RuntimeStats` | Tells |
|---|---|
| `alive`, `parked` | Tasks that have not ended, and those that wait |
| `schedulers[i].ready` | Tasks that could run now. A number that stays high means too much work for the cores |
| `schedulers[i].stalls`, `longest_turn_ns` | Tasks that held a core for too long |
| `schedulers[i].steals` | Tasks that an idle core took over |
| `helpers[i].queued`, `longest_wait_ns` | Blocking calls in line for a thread, by kind |
| `calls_on_scheduler` | Blocking calls that got no thread and held up a core |
| `trapped` | Tasks that ended by a contained trap, the same count as `std.tasks.trap_counts().tasks`, see [traps](16-traps.md) |
| `turns`, `delays` | Histograms: how long a turn takes, and how long a woken task waits for its turn |

## The rules

1. **The counters are always on.** `measure_times(true)` is off at the start, as it reads the clock twice a turn. It needs a scope that has been opened.
2. **Read them every few seconds, not for every request.** `runtime_stats` looks through a table of 65,536 places.
3. **`below_ns(percent)` answers with a power of two,** the upper end of the bucket.
4. **A task-local value is one `u64`,** and a program has 64 of them. Make each key once, at the start. For more, let the word be a key into a table of
   your own.
5. **A child gets a copy at the fork.** What it sets does not reach its parent. A value that is a key can name something that has
   ended by then.

## If you know Tokio

| Tokio | Here |
|---|---|
| `Handle::metrics()` | `std.tasks.runtime_stats()` |
| `Handle::dump()` | `std.tasks.dump_tasks()` |
| `task_local!`, unset in a spawned task | `std.tasks.LocalKey`, copied to children |
| `tokio-console`, hooks on spawn and end | No counterpart |
