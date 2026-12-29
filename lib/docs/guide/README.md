# The Myaku guide

One page per topic, for someone who knows Tokio. Every example is a file that is built and run, and its output is compared
with the page. Each page ends with a table from Tokio's names to the ones here.

1. [Tasks and scopes](01-tasks-and-scopes.md)
2. [Task sets](02-task-sets.md)
3. [Stopping work: `Cancel`](03-cancel.md)
4. [Deadlines and timeouts](04-deadlines.md)
5. [Waiting on many things: `Select`](05-select.md)
6. [Queues](06-queues.md)
7. [Locks and limits](07-locks.md)
8. [Watch and broadcast](08-watch-and-broadcast.md)
9. [Bytes and frames](09-io-and-frames.md)
10. [Blocking calls and long computations](10-blocking-calls.md)
11. [Testing: a stopped clock, and task orders from a seed](11-testing.md)
12. [Streams](12-streams.md)
13. [Shutdown](13-shutdown.md)
14. [Looking inside a running program](14-looking-inside.md)
15. [Moving from Tokio, item by item](15-from-tokio.md)
16. [Traps: a bug in one task](16-traps.md)
17. [Stacks and the number of tasks](17-stacks.md)
18. [A worker loop](18-worker-loop.md)

New here and coming from Tokio? Read pages 1, 3 and 5, and then page 15.

Three pages to look things up in:

- [Limits](../limits.md): what cannot be done, and what to do about it. **Read it before you go to production.**
- [What a cancel ends](../cancel-table.md): every wait of the library.
- [Differences from Tokio, and what is left out](../from-tokio.md), each with its reason.

## Three rules that hold everywhere

1. **A value that was returned counts, unless a wait inside the block was cut, or the block asked `std.tasks.scope_cancelled()` and got `true`.** Then `timeout`, `deadline` and `Cancel.scope`
   answer `.None`, and a task of a set ends as `Cancelled`, also if the block caught the failure and returned a value. What the block took
   before is gone with it. So **receive once per block**, or put what you take into a buffer outside: [an example](04-deadlines.md#receive-once).
   - A single receive that is cut has taken nothing.
   - The forms with `strict` in their name drop a late value as well.
   - Some writes are not whole after a cut. The plain `send` of a Myaku queue loses the item it was still waiting to send, and
     `PipeEnd.write` and `copy` do not say how far they came.
2. **Arm order holds.** Of several ready arms of a select the one added first wins, also after a sleep. The one exception is a
   queue whose item ended the sleep: it is returned first, so that the item is not lost.
3. **A lasting state stays ready.** An arm for "cancelled", "closed" or "there is room" is ready on every wait while that
   holds. A loop that goes on turns it off.

## Check the pages

```sh
docs/scripts/check.sh
```

It needs the Blood described in the [README](../../README.md#what-you-need). A new example is one file in `examples/`, with a namespace of its
own, linked from the page that shows it.
