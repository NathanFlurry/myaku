# What a cancel ends

<!-- Written by tests/scripts/matrix.sh --table. Change the tests in tests/matrix/, not this file. -->

Every public wait of the library, and what a cancel does to it. **This page is written by the tests.** Behind each row
stand up to five checks, each over 200 task orders, and a public wait without a row fails the tests.

| Column | Question |
|---|---|
| A cancel ends it | The task sleeps in the wait, nothing comes, and its scope is cancelled. Does the wait end? |
| In a cancelled scope | The scope was cancelled before the call, and what the call waits for is there. What does it do? |
| What it holds | The cancel comes while the wait takes or gives something. What becomes of that? |

The [waits of the standard library](limits.md#waits-that-a-cancel-does-not-end) that go on are on the page about limits. How to stop work is on
the guide page about [`Cancel`](guide/03-cancel.md).

## Waits that go on

Look here first. A cancelled task stays in these until they are over.

| Wait | A cancel ends it | In a cancelled scope | What it holds |
|---|---|---|---|
| `Lock.with` | **No:** it goes on by design, so that cleanup works in a cancelled scope; the form that a cancel ends is `Lock.with_cancel` | **Works as ever** | Nothing it took is lost |
| `RwLock.read` | **No:** it goes on by design, so that cleanup works in a cancelled scope; the form that a cancel ends is `RwLock.read_cancel` | **Works as ever** | Nothing it took is lost |
| `RwLock.write` | **No:** it goes on by design, so that cleanup works in a cancelled scope; the form that a cancel ends is `RwLock.write_cancel` | **Works as ever** | Nothing it took is lost |
| `task.Keyed.shutdown` | **No:** it goes on by design, so that cleanup works in a cancelled scope; it cancels the tasks it waits for itself | **Works as ever** | Nothing it took is lost |
| `task.WorkSet.shutdown` | **No:** it goes on by design, so that cleanup works in a cancelled scope; it cancels the tasks it waits for itself | **Works as ever** | It takes nothing: the end of each piece of work stays with its handle, see `Work.finish` |
| `task.Work.finish` | **No:** it goes on by design, so that cleanup works in a cancelled scope; it cancels the tasks it waits for itself | **Works as ever** | Nothing it took is lost |
| `testkit.Script.play_read` | **No:** it never sleeps: the script has the answer or fails | Fails, and takes nothing | Nothing it took is lost |
| `testkit.Script.play_write` | **No:** it never sleeps: the script has the answer or fails | Fails, and takes nothing | Nothing it took is lost |

## Waits that a cancel ends

| Wait | A cancel ends it | In a cancelled scope | What it holds |
|---|---|---|---|
| `queue.Rx.recv` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `queue.Tx.closed` | Yes | Fails, and takes nothing | It takes nothing |
| `queue.Tx.reserve` | Yes | Fails, and takes nothing | No place is lost |
| `queue.Tx.reserve_many` | Yes | Fails, and takes nothing | No place is lost |
| `queue.Tx.send` | Yes | Fails, and takes nothing | The item is dropped, and has not arrived; `queue.Tx.send_or_back` returns it |
| `queue.Tx.send_or_back` | Yes | Fails, and takes nothing | What was not sent comes back in the error |
| `Cancel.wait` | Yes | Fails, and takes nothing | It takes nothing |
| `Counter.wait_zero` | Yes | Fails, and takes nothing | It takes nothing |
| `Deferred.wait` | Yes | Fails, and takes nothing | It takes nothing |
| `Gate.pass` | Yes | Fails, and takes nothing | It takes nothing |
| `body.Writer.reader_left` | Yes | Fails, and takes nothing | It takes nothing |
| `broadcast.Sender.wait_closed` | Yes | Fails, and takes nothing | It takes nothing |
| `oneshot.Sender.wait_closed` | Yes | Fails, and takes nothing | It takes nothing |
| `watch.Sender.wait_closed` | Yes | Fails, and takes nothing | It takes nothing |
| `Lock.acquire` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Lock.with_cancel` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `RwLock.acquire_read` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `RwLock.acquire_write` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `RwLock.read_cancel` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `RwLock.write_cancel` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Semaphore.acquire` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Notify.wait` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Waiter.wait` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `body.Reader.next` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `body.Writer.write` | Yes | Fails, and takes nothing | The chunk is dropped, and has not arrived; `body.Writer.write_or_back` returns it |
| `body.Writer.write_or_back` | Yes | Fails, and takes nothing | What was not sent comes back in the error |
| `broadcast.Receiver.recv` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `io.PipeEnd.read` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `io.PipeEnd.write` | Yes | Fails, and takes nothing | A first part may have arrived, and the call does not say how much |
| `io.PipeEnd.write_some` | Yes | Fails, and takes nothing | Nothing was written |
| `oneshot.Receiver.recv` | Yes | **Works as ever**: an answer that is there is returned | Nothing it took is lost |
| `queue.recv` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `stream.recv_batch` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `watch.Receiver.changed` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `watch.Receiver.wait_for` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Cancel.scope` | Yes: it ends the wait inside the block, and the block goes on to its end | **Works as ever**: the block runs, and a wait in it that a cancel ends fails | The value of the block is kept, unless a cancel of its token cut a wait inside the block, or the block asked `std.tasks.scope_cancelled` and got true |
| `Cancel.scope_cut` | Yes: it ends the wait inside the block, and the block goes on to its end | **Works as ever**: the block runs, and a wait in it that a cancel ends fails | The value of the block comes back in any case, marked Cut if a cancel of its token cut a wait inside the block, or the block asked `std.tasks.scope_cancelled` and got true |
| `Cancel.scope_strict` | Yes: it ends the wait inside the block, and the block goes on to its end | **Works as ever**: the block runs, and a wait in it that a cancel ends fails | It drops the value of a block that ends after the cancel, as its name says; `Cancel.scope` keeps it |
| `time.deadline` | Yes: it ends the wait inside the block, and the block goes on to its end | **Works as ever**: the block runs, and a wait in it that a cancel ends fails | The value of the block is kept, unless the deadline cut a wait inside the block, or the block asked `std.tasks.scope_cancelled` and got true |
| `time.timeout` | Yes: it ends the wait inside the block, and the block goes on to its end | **Works as ever**: the block runs, and a wait in it that a cancel ends fails | The value of the block is kept, unless the deadline cut a wait inside the block, or the block asked `std.tasks.scope_cancelled` and got true |
| `time.retry` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `time.sleep_until` | Yes | Fails, and takes nothing | It takes nothing |
| `time.Interval.tick` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Once.get_or_init` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Loader.get` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Select.wait` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Select.wait_fair` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Select.wait_random` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `Select.wait_until` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `task.Keyed.next` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `task.Keyed.wait_idle` | Yes | Fails, and takes nothing | It takes nothing |
| `task.all` | Yes: it reaches the tasks, and the call ends when they have | **Works as ever** | Nothing it took is lost |
| `stream.map_ordered` | Yes | Fails, and takes nothing | A cancel ends the calls of the caller's block that run, and the items they had are gone; the items not taken yet stay |
| `stream.map_unordered` | Yes | Fails, and takes nothing | A cancel ends the calls of the caller's block that run, and the items they had are gone; the items not taken yet stay |
| `stream.merge` | Yes | Fails, and takes nothing | The one item it holds while the output is full is dropped; `stream.merge_or_back` returns it |
| `stream.merge_or_back` | Yes | Fails, and takes nothing | The item it could not deliver is returned |
| `io.TwoWay.copy_pipes` | Yes | Fails, and takes nothing | Nothing it took is lost |
| `io.TwoWay.copy_sockets` | Yes | Fails, and takes nothing | Nothing it took is lost |
