# Changelog

## Unreleased

- A guide of 18 pages for someone who knows Tokio, in `docs/guide`. `docs/scripts/check.sh` builds and runs their
  examples and compares what they print with the pages.
- Three pages to look things up in, in `docs`: the limits, what a cancel does to each wait, and all differences from
  Tokio. The second is written by the tests, with `tests/scripts/matrix.sh --table`.
- `Select`: wait on queues, timers, signals and sockets in one reusable wait set. In arm order, in
  rotation, or with a seeded random start. Arms can be removed, and their places are used again.
  One socket arm can change what it waits for with `set_interest`, so a task can read always and write only
  while it has output.
  - The arm order holds after a sleep too: when several arms are ready at the wake, the one added first wins. The one
    exception is a queue that ended the sleep, whose item is returned first, so that none is lost.
  - `state` adds an arm for a lasting state, which is ready on every wait while its word is not 0, and `add_state`
    gives an arm made earlier such a state.
  - One arm can hold several sockets with `set_socket`, and `ready_fd` says which of them is ready.
  - An arm for a state is ready on every wait while the state holds, not once: closed, answered, a count at zero, the
    end of a body, free permits, room, and something to read. A loop that goes on turns such an arm off.
    One bound with `attach` may win once more after the state ended.
  - An arm that a type made with its `arm` also wins for what is bound to it later: a `Notify`, a change of a watch, a handle from
    `signal_of`. Before, such a signal was dropped without an error while the state of the arm did not hold, and the select
    slept on.
  - `wake_of` gives a handle for whoever sets the word of a `state`: it makes the select look and never wins by itself, which
    is what `signal_of` did on such an arm before. `state_by` makes an arm whose changes a `Notify` tells.
  - An arm ends with the handle it was made from, and is quiet from then on, also while other handles to the same thing
    are left. So a waiter keeps its handle for as long as it waits on the arm: a count that reaches zero, or a semaphore
    that is closed, through another handle after that is not seen.
- `Cancel`: a cancel token to store, hand out and select on, with children that are cancelled with their
  parent. The arm of a cancelled token is ready on every wait.
  - `Cancel.scope` runs a block in the calling task and ends its waits when the token is cancelled. It keeps a value the
    block returned unless the cancel cut a wait inside it. `scope_strict` drops a value that comes after the cancel, and
    `scope_cut` says whether the block ended, was cut, or did not start.
- `Gate`: a flag tasks wait at. An opening lets every waiting task pass, even if the gate shuts at once. Its arm is
  ready on every wait while the gate is open.
- Every wait gives other tasks a turn, also when it need not wait, and in a scope that is cancelled already it fails before
  it takes anything. The waits a cancel does not end give turns too: `Lock.with`, `RwLock.read` and `write`, `Work.finish`,
  both `shutdown`s and `task.all`. `oneshot.Receiver.recv` still returns an answer that is there, as the call takes the receiver.
  `retry` does not call its block in a cancelled scope, and `Loader.get` starts no load there.
- A wait whose scope is cancelled before its task runs again fails, also if what it waited for came first: `Cancel.wait`,
  `Gate.pass`, `Notify.wait` and `Waiter.wait`, and what is built on them, such as `Counter.wait_zero`, the waits of `Once` and
  `Loader`, a read or write of an `io` pipe, and the waits of a task set. Before, such a wait succeeded. Nothing is lost: a
  wake of `notify_one` goes to the next in line or is stored, a `Waiter` keeps its wake for its next wait, and the token is
  still cancelled.
- Waiting on a `Cancel`, a `Gate` or a `Notify` makes no allocation once one task has waited there, and a select
  takes less of the waiting task's stack.
- `Semaphore`: a fair count of permits that can be closed, whose waits end on a cancel and can be a select
  arm. Permits move between tasks, split, merge, and can be used up.
- `Notify`: wake one waiting task or all of them, in a wait of its own or as a select arm.
  A wake for one never goes to an arm that is off, and an arm that leaves with a wake it has not shown hands it on.
- `watch`: the latest value with a version, for many senders and receivers. A value that must be used up,
  such as a `Shared`, is read in place, and `close_with` gives it back at the end. A sender can wait in a select
  until no receiver is left.
  - A watch whose value a trapped edit left half changed can be closed, also after a `send` or `replace` trapped on it.
    Before, closing its last sender trapped then. `close_with` hands over the value that such a `replace` left behind.
- `broadcast`: every receiver gets every value, or learns exactly how many it missed. Sending never waits, and
  a receiver can be a select arm. Tasks may share one receiver; each value then goes to one of them. The capacity
  is at least 1.
- `queue`: a receive from a std channel that a cancel ends, a weak sender, and a bounded queue whose
  senders can reserve a place, wait for one in a select, and learn that the receiver left.
  `send_or_back` returns the item when a cancel or the close ends the wait, `reserve_many` takes several places
  at once, and `close_sending` ends the senders while the receiver takes what is left.
- `body`: a bounded stream of byte chunks that ends as finished or failed. The reader gets every chunk
  before the verdict, and the writer learns when the reader left. A chunk can be written without waiting,
  and room for one can be a select arm. `write_or_back` returns a chunk that was not written.
- `oneshot`: one value, sent once. A reply nobody sends is a compile error, a value that was not
  received is handed back, and either side can be a select arm.
- `Once`, `Deferred` and `Counter`: a value made by the first caller that needs it, one answer for many
  waiters, and a count to wait on until it is zero. `Once.set` gives the value back when it does not set it.
  `Deferred` and `Counter` can be select arms.
- `Loader`: callers that ask for the same key at the same time share one load. A cancelled caller only stops
  waiting; the others still get the result.
- `time`: deadlines that keep a value the block returned, however late, unless they cut a wait inside it, and
  that do not start a block they are too late for. `deadline_work_first` always starts it, as Tokio does, and
  with `deadline_strict` a late value is dropped. Intervals with three rules for a late tick, a set first tick
  and resets, and retry with backoff. A deadline runs its block in the calling task and starts no other.
- `myaku.io`: an in-memory two-way pipe with back-pressure whose reads and writes can both be select
  arms, and copy and exact reads over any byte stream. `FrameReader` and `FrameWriter` carry length-prefixed
  frames and lose no byte when a read or a write is cut. `myaku.testkit.Script`: a scripted byte stream for tests.
- `Lock` and `RwLock`: fair locks that may be held across a wait, by a block or by a ticket that moves
  between tasks. A write ticket can be turned into a read ticket. Readers of an `RwLock` run at once.
  - A task that traps inside a section, in a task set opened with `isolate`, marks its lock: who waits for it and who asks
    later traps instead of waiting for ever. This needs a standard library with `std.tasks.trap_guard_of`.
  - The same for a `Once`: when the `init` of such a task traps, the next caller tries.
  `with_cancel`, `read_cancel` and `write_cancel` are the forms whose wait a cancel ends, and a lock whose
  holder was lost is marked, so nobody waits for it for ever.
- `stream`: run a function on at most N items of a queue at once, with results in input order or as they
  are ready; merge two queues; receive in batches. `merge_or_back` is a merge that returns the item it had in hand
  when it was cut.
- A receive, a permit, a lock or a place in a queue that is there at once still gives other tasks a turn, so a
  loop over one cannot keep its core or outlive its deadline.
- `testkit`: run a test with the clock paused, move the clock, let every task run until it waits, count the
  tasks that wait, and try a test under many task orders; the first order that fails is named by its seed.
  Needs cheap tasks.
- `task`: tasks by key, where starting a key again cancels the task that had it and ends arrive by key; running
  work as a select arm, which must be finished and so cannot be forgotten; and one task per item without a limit.
  - A task whose body returned before a cancel cut one of its waits ends with its value, also if the cancel came
    first. Before, the value was dropped.
  - `Keyed.shutdown` and `WorkSet.shutdown` close a set, cancel its tasks, and return after a limit with the tasks
    that still run. `Work.id` is the number a piece of work is named by.
  - Sets take a `myaku.task.SetOpts` of their own, whose results are on by default, in place of std's.
  - `Keyed.next` fails `NoResults` in a set made without results. `Keyed.wait_idle` waits until no task runs.
