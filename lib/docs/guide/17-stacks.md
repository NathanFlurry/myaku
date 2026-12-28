# Stacks and the number of tasks

**A cheap task has a stack of a fixed size: 256 KiB, unless you ask for more.** It does not grow. Memory is used only for the part a
task has touched, at least one page of 4 KiB, so many waiting tasks are cheap.

**Running out of stack ends the process,** also in an [isolated set](16-traps.md). The usual cause is a function that calls itself as often as
its input says. The last words of such a program are "ran out of stack: it has 256 KiB", with the names of the three settings below.

| You have | Use |
|---|---|
| Input that nests | A limit on the depth. **Always, whatever the stack** |
| One deep call | `std.tasks.on_stack(kib) { }` |
| A set whose tasks all go deep | `SetOpts { stack_kib: 1024 }` |
| Plain forks that go deep | `std.tasks.with_fork_stack(kib) { }` |
| Another size for all tasks | `BLOOD_FIBER_STACK_KIB` in the environment |

The sizes are 64, 256, 1024 and 8192 KiB. Any other number takes the next larger one.

## Example

A parser that calls itself for every bracket, and refuses more than its caller allows:

```blood
/// How deep the brackets at the front of `text` are nested. It calls itself once for each, and refuses more than `limit`.
fn depth(text: [u8], at: u64, limit: u64) -> u64 fails { TooDeep } {
    if at >= text.len() || text[at] != '[' { return 0 }
    if at >= limit { fail TooDeep {} }
    1 + depth(text, at + 1, limit)?
}
```

```blood
/// One call on a large stack. The task waits for it and goes on with its own.
fn depth_on_large_stack(text: Vec<u8>) -> str {
    let got = std.tasks.on_stack(8192) { try depth(text, 0, 40_000) }
    match got { .Ok(n) => "$n deep", .Err(_) => "refused" }
}
```

```blood
/// A set whose tasks all have large stacks. A task pays for the part it touches.
fn depths(sizes: Vec<u64>) -> str needs { std.tasks.Tasks, std.sys.Poll } {
    let total = std.sync.Atomic.new<u64>(0)
    let opts = std.tasks.SetOpts { stack_kib: 1024 }
    let refused = std.tasks.TaskSet.run<u64, (), u64>(opts, { move n => { let _ = total.fetch_add(depth(brackets(n), 0, 20_000) catch { TooDeep { .. } => 0 }, std.sync.Ordering.SeqCst) } }) { set =>
        let start = set.spawner()
        let refused: u64 = 0
        // `start` hands the value back when there is no room for one more stack.
        for n in sizes { if start.start(n) is .Err(_) { refused += 1 } }
        start.release()
        set.close()
        let _ = try set.wait_idle()
        refused
    }
    "${total.load(std.sync.Ordering.SeqCst)} deep in all, refused: $refused"
}
```

[`17_nested.blood`](examples/17_nested.blood) prints:

```text
40000 deep
refused
21000 deep in all, refused: 0
room for more than 1,000 tasks: true
```

## How many tasks fit

Linux gives a process 65,530 memory maps by default, and each stack takes two. **That is room for about 30,000 tasks.** For more, raise
`vm.max_map_count` on the machine.

- **`std.tasks.room()`** says how many more fit.
- **`Spawner.start` refuses** when there is no room, and hands the value back. An accept loop can then tell its peer.
- **A plain `fork` that finds no stack ends the process.** So start tasks by the thousand in a set.

## The rules

1. **Set the limit from the stack, with room to spare.** Try the deepest input you allow in a test, on a task with the stack it will have.
2. **`on_stack` runs its block in a task of its own.** So it must not take a lock that the caller holds. The values that follow a task are copied into it, and
   what it sets there does not come back. Before the program has opened a scope there are no tasks, and it just calls its block, on the thread's stack.
3. **A larger stack costs address space, not memory.** But memory that a deep call has touched stays with that stack for a while.
4. **With a thread per task,** stacks are of 8 MiB and `on_stack` just calls its block.

## If you know Tokio

| Tokio | Here |
|---|---|
| A task has no stack of its own. It runs on the stack of its worker, 2 MiB by default | 256 KiB for each task |
| `thread_stack_size` | `BLOOD_FIBER_STACK_KIB`, `stack_kib` |
| A waiting task takes the size of its future | At least one page of 4 KiB |
| Tasks are limited by memory | Also by `vm.max_map_count` |
