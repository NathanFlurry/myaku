# Testing: a stopped clock, and task orders from a seed

Code that waits is hard to test with real time: the test is slow, or it fails on a busy machine. `myaku.testkit` gives a test three
things:

| You want | Use |
|---|---|
| An hour that takes no time | `testkit.paused() { }`, `testkit.advance(d)` |
| To know that a task waits, and not that it is just slow | `testkit.run_until_idle()`, `testkit.parked()` |
| The one task order in a hundred that breaks your code | `testkit.sweep(100) { }` |

**All three need cheap tasks,** `std.tasks.FiberTasks`. The operating system orders threads, and nobody can stop their clock.

## A stopped clock

The code under test ends a session after an hour without a message:

```blood
/// Counts messages until none came for an hour.
fn count_until_idle(inbox: std.sync.Receiver<str>, seen: std.sync.Atomic<u64>) needs { std.sys.Poll } {
    loop {
        let got = myaku.time.timeout(std.time.seconds(3600)) { got_message(inbox) }
        if got != .Some(true) { return }
        let _ = seen.fetch_add(1, std.sync.Ordering.SeqCst)
    }
}
```

The test runs through two hours of it and waits for none of them:

```blood
test "the session ends one hour after its last message" {
    provide { std.sys.Host, std.tasks.FiberTasks } {
        let inbox = std.sync.Channel.new<str>(8)
        let messages = inbox.with_receiver { rx => rx.share() }
        let seen = std.sync.Atomic.new<u64>(0)
        myaku.testkit.paused() {
            scope {
                let session = fork { count_until_idle(messages, seen) }
                // The session has started and waits for a message.
                myaku.testkit.run_until_idle()
                assert myaku.testkit.parked() == 1

                // 59 minutes of silence are fine, and a message starts the hour again.
                myaku.testkit.advance(std.time.seconds(59 * 60))
                let _ = inbox.send("hello")
                // Without this line the clock would jump past the old hour before the session reads "hello".
                myaku.testkit.run_until_idle()
                myaku.testkit.advance(std.time.seconds(59 * 60))
                assert myaku.testkit.parked() == 1
                assert seen.load(std.sync.Ordering.SeqCst) == 1

                myaku.testkit.advance(std.time.seconds(60))
                assert myaku.testkit.parked() == 0
                session.join_ok()
            }
        }
        assert seen.load(std.sync.Ordering.SeqCst) == 1
        std.sync.Receiver.release(move messages)
        std.sync.Channel.release(move inbox)
    }
}
```

- **The clock moves only when you say so, or when every task waits.** Then it jumps to the next deadline. So most tests need no
  `advance`: a `sleep` of an hour just returns.
- **Call `run_until_idle` before an `advance`.** A task that was woken and has not run yet still has its old deadline. The clock jumps in
  one step, and the task would find that deadline passed.
- **`parked` counts the tasks that wait now.** An open task set has a waiting task of its own, which counts too.

## Task orders

Two tasks raise a count. The mistake shows only if one runs between the read and the write of the other:

```blood
/// Wrong on purpose: another task may raise the count between the read and the write.
fn raise(count: std.sync.Atomic<u64>) {
    let seen = count.load(std.sync.Ordering.SeqCst)
    std.tasks.fiber_yield()
    count.store(seen + 1, std.sync.Ordering.SeqCst)
}
```

A sweep runs its block once per seed, and the seed picks the order of the tasks:

```blood
test "a sweep finds the order in which a count is lost" {
    provide { std.sys.Host, std.tasks.FiberTasks } {
        let bad = myaku.testkit.sweep(100) { _ =>
            let count = std.sync.Atomic.new<u64>(0)
            raise_twice(count)
            count.load(std.sync.Ordering.SeqCst) == 2
        }
        // A test of your own asserts `is .None`. Here the mistake is known, and the sweep has to find it.
        assert bad is .Some(_)
    }
}
```

- **Return `false` from the block, and do not `assert` in it.** A failed `assert` ends the test before the seed is written.
- **The seed that failed is written to standard error.** Call `std.tasks.fiber_seed(seed)` before the block to run that order again:

```blood
test "two runs of one seed take the same turns" {
    provide { std.sys.Host, std.tasks.FiberTasks } {
        std.tasks.fiber_seed(7)
        let count = std.sync.Atomic.new<u64>(0)
        raise_twice(count)
        let first = std.tasks.schedule_digest()
        std.tasks.fiber_seed(7)
        raise_twice(count)
        assert std.tasks.schedule_digest() == first
    }
}
```

These tests are in [`11_sessions.blood`](examples/11_sessions.blood).

## When a test hangs

On a stopped clock it does not hang, it traps:

- **If every task waits and no deadline is left,** the test writes a line for each task to standard error, with what it waits for, and
  ends.
- **If a cancelled task goes on waiting in a loop,** the backtrace shows that loop. Its waits fail at once, so the clock could never move.

Two tasks that wait for each other over a socket still hang. Use a [pipe](09-io-and-frames.md) in the test.

## The rules

1. **Start before the first `fork`.** Later it traps.
2. **Test mode lasts until the test ends,** also after the block of `paused`. The next test starts with a running clock.
3. **Everything runs on one core.** So a sweep finds mistakes in the order of tasks. It does not find two cores that touch the same memory
   at once. Run such a test with `BLOOD_FIBER_WORKERS=4` and a running clock as well.
4. **Sockets, child processes and `std.sys.Clock.wall()` keep to real time.** Test a protocol over a pipe, or over
   `myaku.testkit.Script`, which plays bytes you wrote down and checks the answers.
5. **`std.tasks.blocking` runs its block in place.** The other tasks get one turn before it.
6. **For a test that runs on threads too,** begin with `if !myaku.testkit.test_mode() { return }`.

`std.tasks.TreeClock` gives some of the tasks a clock of their own that runs ahead, lags behind or stands still. That tests what happens when
the clocks of two machines disagree.

## If you know Tokio

| Tokio | Here |
|---|---|
| `time::pause`, `start_paused = true` | `testkit.paused() { }` |
| `time::advance(d).await` | `testkit.advance(d)`, which also runs what falls due |
| The clock jumps when all tasks are idle | The same |
| `tokio_test::io::Builder` | `myaku.testkit.Script` |
| `loom` | `testkit.sweep` comes closest. It tries random orders and not all of them, and switches tasks only where they wait or yield |
