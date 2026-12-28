# Tasks and scopes

**Write code that waits, not code that is polled.** A Blood task is a stack: it calls `sleep` or `recv`, stops there, and
goes on when there is something to do. There is no `async`, no `await` and no future that somebody has to drive.
Tasks, scopes, `all` and `race` are Blood's own. Myaku adds what stands on the other pages.

## Example

One slow call, as a plain function:

```blood
/// One slow call. The code just waits; the scheduler runs other tasks meanwhile.
fn load(page: u64) -> str needs { std.tasks.Tasks } fails { Missing, std.tasks.Cancelled } {
    std.tasks.sleep(std.time.millis(5))?
    if page == 404 { fail Missing { page } }
    "page $page"
}
```

`all` runs its blocks at the same time and gives all results. If one fails, the others are cancelled:

```blood
/// Both pages, or the first failure.
fn load_two(a: u64, b: u64) -> str needs { std.tasks.Tasks } fails { Missing, std.tasks.Cancelled } {
    let (x, y) = all { load(a)?, load(b)? }
    "$x and $y"
}
```

`race` gives the first result, and cancels the others:

```blood
/// The first mirror to answer. The other one's sleep is cut.
fn load_fastest() -> str needs { std.tasks.Tasks } fails { std.tasks.Cancelled } {
    race {
        { std.tasks.sleep(std.time.seconds(60))?; "the slow mirror" },
        { std.tasks.sleep(std.time.millis(5))?; "the fast mirror" },
    }
}
```

`fork` starts one task inside a `scope`:

```blood
/// Counts words in a task of its own. The scope ends when its tasks have ended, so the task may borrow `text`.
fn count_words(text: str) -> u64 needs { std.tasks.Tasks } {
    scope {
        let words = fork { text.split(" ").len() }
        // This task could do something else here.
        words.join_ok()
    }
}
```

The program picks how tasks run, once, in `main`:

```blood
pub fn main() -> u8 {
    provide { std.sys.Host, std.tasks.FiberTasks } {
        say(load_two(1, 2) catch { Missing { page } => "no page $page", std.tasks.Cancelled { .. } => "cancelled" })
        say(load_two(3, 404) catch { Missing { page } => "no page $page", std.tasks.Cancelled { .. } => "cancelled" })
        say(load_fastest() catch { std.tasks.Cancelled { .. } => "cancelled" })
        say("words: ${count_words("a scope waits for its tasks")}")
        0
    }
}
```

[`01_pages.blood`](examples/01_pages.blood) prints:

```text
page 1 and page 2
no page 404
the fast mirror
words: 6
```

To run it, take the setup from the [README](../../README.md#example), put the file in place of `app/main.blood`, and
build `guide01.main` instead of `app.main` with a package named `guide01`.

## The rules

1. **A scope waits for its tasks.** So a task may borrow what lives around the scope, and no task is left behind.
2. **There is no detached task.** One that outlives the function that starts it belongs to a set, which its owner opens
   further out: [Task sets](02-task-sets.md).
3. **Failures are part of the signature.** `fails { Missing, std.tasks.Cancelled }` lists what a caller has to handle or
   pass on with `?`.
4. **A task gives way when it waits, and at no other time.** One that computes for long holds up a core. Call
   `std.tasks.checkpoint()?` in a long loop, or move the work to a helper thread with `std.tasks.blocking() { }`. C calls that
   block belong there too.
5. **Tasks run on all cores, and move between them.** Two tasks can touch the same value at the same moment, so share it
   through a [lock](07-locks.md), an atomic or a [queue](06-queues.md). After a wait, a task may be on another thread.

`std.tasks.FiberTasks` gives each task a small stack; `std.tasks.PoolTasks` gives each an OS thread. The rest of the program is
the same.

## If you know Tokio

| Tokio | Here |
|---|---|
| `async fn`, `.await` | A plain function; every call may wait |
| `tokio::spawn` | `fork { }` in a `scope { }`, or a [task set](02-task-sets.md) |
| `JoinHandle::await` | `join()`, a `Result` with the task's own failure; `join_ok()` if it cannot fail |
| `JoinHandle::abort` | Not `Task.cancel`: that cancels the whole scope, siblings included. Use a [token](03-cancel.md) or a set |
| `join!`, `try_join!` | `all { }` |
| `select!` over calls that may be cut | `race { }` |
| `select!` in a loop | [`myaku.Select`](05-select.md) |
| `spawn_blocking` | `std.tasks.blocking() { }` |
| A panic ends one task | A trap ends the process, unless the task is in a set opened with `isolate` |
