# Locks and limits

**Use std's `Shared<Mutex<T>>` for a short section that never waits.** Take one of these when the holder waits:

| You want | Use |
|---|---|
| One task at a time, across a wait | `myaku.Lock` |
| Many readers or one writer | `myaku.RwLock` |
| At most N at once | `myaku.Semaphore` |

All three are fair: first come, first served.

## Example

The lock is held across a sleep. Without it, ten deposits at once would overwrite each other:

```blood
/// Reads the balance, waits as a database would make it, and writes. Without the lock the updates would overwrite
/// each other.
fn deposit(account: myaku.Lock<u64>, amount: u64) needs { std.tasks.Tasks, std.sys.Poll } {
    account.with { mut balance =>
        let before = balance
        let _ = try std.tasks.sleep(std.time.millis(1))
        balance = before + amount
    }
}
```

A wait for the lock that can give up:

```blood
/// Holds the lock and asks for it again. `with` would wait for ever; the wait of `with_cancel` ends with the limit.
fn ask_while_held(account: myaku.Lock<u64>) -> str needs { std.tasks.Tasks, std.sys.Poll } {
    let held = account.acquire() catch { std.tasks.Cancelled { .. } => return "cancelled" }
    let got = myaku.time.timeout(std.time.millis(10)) {
        account.with_cancel { mut balance => "balance $balance" } catch { std.tasks.Cancelled { .. } => "cut" }
    }
    account.unlock(move held)
    got ?? "gave up"
}
```

At most three at a time:

```blood
/// The most tasks that worked at the same time under a semaphore of three.
fn most_at_once(jobs: Vec<u64>) -> u64 needs { std.tasks.Tasks, std.sys.Poll } {
    let limit = myaku.Semaphore.new(3)
    let now = std.sync.Atomic.new<u64>(0)
    let most = myaku.task.all<u64, u64>(jobs) { _ =>
        let permit = limit.acquire(1) catch { _ => return 0 }
        let running = now.fetch_add(1, std.sync.Ordering.SeqCst) + 1
        let _ = try std.tasks.sleep(std.time.millis(2))
        let _ = now.fetch_sub(1, std.sync.Ordering.SeqCst)
        permit.release()
        running
    }
    limit.release()
    let top: u64 = 0
    for n in most { top = std.num.max<u64>(top, n) }
    top
}
```

Two readers that are in at the same time, each waiting for the other:

```blood
/// Two readers that each wait for the other while they read: possible only because both are in at once.
fn readers_meet(settings: myaku.RwLock<Settings>) -> str needs { std.tasks.Tasks, std.sys.Poll } {
    let both_in = std.sync.Latch.new(2)
    scope {
        let a = fork { settings.read { s => { both_in.count_down(); both_in.wait(); s.theme.clone() } } }
        let b = fork { settings.read { s => { both_in.count_down(); both_in.wait(); s.size } } }
        "theme ${a.join_ok()}, size ${b.join_ok()}"
    }
}
```

[`07_locks.blood`](examples/07_locks.blood) prints:

```text
balance: 55
asked while held: gave up
never more than three at once: true
two readers at once: theme light, size 12
```

## The rules

1. **The value is reached inside a block.** The lock is given back on every way out of it. To hold it for longer, `acquire()` gives a ticket
   that has to go back with `unlock`; the compiler checks that.
2. **`with`, `read` and `write` wait until they have the lock, cancelled or not,** so that cleanup can still use the value. The waits
   *inside* the block are cut as usual. A deadline around `with` does not end the wait for the lock either.
3. **`with_cancel`, `read_cancel`, `write_cancel` and every `acquire` end on a cancel.** They then fail `Cancelled` and hold nothing.
4. **Do not take the same lock inside its own block.** That waits for ever. A second `read` does so too as soon as a writer stands
   in line between the two.
5. **A waiting writer goes before readers that come later,** so a steady stream of readers does not starve it.
6. **A permit is a value.** It can move to another task, and it has to end in `release()`.
7. **A semaphore can be closed.** Everyone in line, and everyone who asks later, gets `myaku.Closed`. That is how to refuse new work
   at a shutdown.

The value of an `RwLock` is looked at by several tasks at once, so it has to be `std.Shareable`. Put a text into a struct, as above:
an `RwLock<str>` does not compile when it is read.

## If you know Tokio

| Tokio | Here |
|---|---|
| `mutex.lock().await` gives a guard | `lock.with { mut v => ... }`, or `acquire`, `get` and `unlock` |
| Dropping the future leaves the line | `with_cancel` and `acquire` do; `with` stays in line |
| `OwnedMutexGuard`, `OwnedSemaphorePermit` | Every ticket and permit is owned |
| `RwLockWriteGuard::downgrade` | `RwLock.downgrade` |
| `Semaphore::close`, `add_permits`, `forget` | `close`, `add`, `forget` |
