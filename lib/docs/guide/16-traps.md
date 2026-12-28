# Traps: a bug in one task

**A trap is a bug: an index out of bounds, an overflow, a failed `assert`.** It is not a failure in the sense of `fails`: no `catch`
sees it. **By default it ends the process.** A task set can keep it in one task.

## Example

```blood
/// Traps when there is no word at `at`: the index is out of bounds.
fn plugin(words: Vec<str>, at: u64) -> str { words[at].clone() }
```

```blood
/// Runs a plugin for each position, each in a task of its own, and names how each ended.
fn run_plugins(positions: Vec<u64>) -> Vec<str> needs { std.tasks.Tasks, std.sys.Poll } {
    let out_of_bounds = std.test.TrapKind.BoundsCheck.code().to_u64()
    let opts = std.tasks.SetOpts { isolate: true, keep_results: true }
    std.tasks.TaskSet.run<u64, str, Vec<str>>(opts, { move at => plugin(["zero", "one", "two"], at) }) { set =>
        let start = set.spawner()
        let ended = set.done()
        for at in positions { let _ = start.start(at) }
        start.release()
        let lines: Vec<str> = []
        for _ in positions {
            let done = myaku.queue.recv<std.tasks.TaskDone<str>>(ended) catch { _ => break }
            lines.push(match done.end {
                .Finished(word) => "finished: $word",
                .Cancelled => "cancelled",
                .Trapped { code } => { if code == out_of_bounds { "trapped: an index was out of bounds" } else { "trapped: code $code" } },
            })
        }
        std.sync.Receiver.release(move ended)
        lines.sort()
        lines
    }
}
```

[`16_plugins.blood`](examples/16_plugins.blood) prints:

```text
finished: one
finished: two
trapped: an index was out of bounds
traps so far: 1
```

The report of the trap goes to standard error:

```text
blood trap: bounds_check in guide16:guide16.plugin at guide16/guide16.blood:5: index 7 out of bounds for len 3 (caught: the process goes on)
```

## What is lost

`isolate` bounds the damage and does not undo it:

| Of the task that trapped | |
|---|---|
| Its `defer` blocks | **Do not run** |
| Its memory, sockets and files | Stay until the process ends |
| Its stack | Is never used again. It takes room for one task |
| Tasks it had forked | Are cancelled and waited for first |
| A std `Mutex` it held | Is poisoned |
| A Myaku `Lock` or `RwLock` whose block it was in | **Is marked: everybody in line for it, and everybody who asks later, traps too.** `is_poisoned` tells |
| A `Held` ticket it had outside of a block | Is lost, and the lock stays taken |
| The turn to run the `init` of a `Once` | Goes to the next caller |
| A `Permit` | Is lost, unless a guard gives it back |
| Anything else that others wait for | Is their problem, unless a guard gives it up |

A guard runs if the task traps, and at no other time. There are two:

- **For a value,** such as a permit: `let kept = std.tasks.trap_guard_of<myaku.Permit>(myaku.Permit.release, move p)`. The guard keeps the
  value until `kept.release()` gives it back, and hands it to the function after a trap.
- **For a number,** such as a key: `std.tasks.with_trap_guard(give_up_row, row) { ... }`.

## The rules

1. **Turn expected errors into failures.** Whatever a peer, a user or a file can cause belongs in `fails`. `isolate` is for bugs.
2. **Isolate tasks that share little,** one per connection or per plugin. A trap in the block of a shared lock spreads to everybody who
   asks for that lock, so keep the work that may trap out of it.
3. **Count them.** `std.tasks.trap_counts()` says how many traps there were and how many stacks they cost. Restart the process after a number that
   you choose.
4. **These still end the process:** a trap in a task that an isolated task forked with a plain `fork`, in code that C called back,
   and running out of [stack](17-stacks.md).
5. **It needs the patched compiler.** `std.tasks.isolates()` says whether a trap can be kept in its task. With any other compiler,
   `isolate` changes nothing.
6. **Only `std.tasks.SetOpts` has `isolate`.** The sets of `myaku.task` do not offer it yet.

## If you know Tokio

| Tokio | Here |
|---|---|
| Every panic ends its task only | A trap ends the process, unless the set was opened with `isolate` |
| `JoinError::is_panic` | `TaskEnd.Trapped { code }` |
| Destructors run while the panic unwinds | Nothing runs but trap guards |
| `catch_unwind` | No counterpart. Run the work in a member of an isolated set |
| `unhandled_panic` | The default: the process ends |
