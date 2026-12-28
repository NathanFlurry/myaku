# Streams

**A stream is a queue that a task fills.** Its next item is a receive. `map`, `filter` and `take` are a loop with an `if`, so Myaku
has no adapters for them. `myaku.stream` has what such a loop cannot do:

| You want | Use |
|---|---|
| Work on up to N items at once, results in input order | `stream.map_ordered` |
| The same, results as they are ready | `stream.map_unordered` |
| One queue out of two, neither held up by the other | `stream.merge`, `stream.merge_or_back` |
| Everything that is ready, up to N items | `stream.recv_batch` |

**`myaku.body` is a stream of byte chunks that says how it ended.** A closed queue does not tell a complete download from one
that broke off. A body does, and its writer learns when nobody reads any more.

## Example

Pages are fetched four at a time and sent on in order, as one body:

```blood
/// The stage in the middle: at most four pages in flight, results in the order they were asked for.
fn fetch_all(wanted: std.sync.Channel<u64>, ready: std.sync.Channel<Result<str, u64>>) needs { std.tasks.Tasks } {
    let out = ready.sink()
    wanted.with_receiver { pages => myaku.stream.map_ordered<u64, Result<str, u64>>(pages, out, 4) { page => fetch(page) } }
    // The map closes nothing, because a queue may have other senders. Here it has none.
    out.close()
    std.sync.Sink.release(move out)
    wanted.close()
}
```

The writer has three ways to end the body:

```blood
/// Writes pages as they come, and says how the body ended.
fn write_pages(pages: std.sync.Receiver<Result<str, u64>>, move body: myaku.body.Writer) needs { std.sys.Poll } {
    let how = myaku.body.End.Finished
    loop {
        let next = myaku.queue.recv<Result<str, u64>>(pages) catch { myaku.Closed { .. } => break, std.tasks.Cancelled { .. } => { how = myaku.body.End.Failed(0); break } }
        match next {
            .Err(page) => { how = myaku.body.End.Failed(page); break },
            .Ok(text) => {
                let sent = body.write(std.bytes.of_str(text)) catch { std.tasks.Cancelled { .. } => { how = myaku.body.End.Failed(0); break } }
                if sent is .Err(_) { how = myaku.body.End.ReaderLeft; break }
            },
        }
    }
    body.end(how)
}
```

The reader takes chunks until there are no more, and then asks how it ended:

```blood
/// Reads the body to its end and reports text and ending.
fn read_all(body: myaku.body.Reader) -> str needs { std.sys.Poll } {
    let text = std.bytes.Bytes.new()
    loop {
        let next = body.next() catch { std.tasks.Cancelled { .. } => break }
        let .Some(chunk) = next else { break }
        text.push_bytes(chunk)
    }
    let all = text.to_str() catch { std.Malformed { .. } => "?" }
    match body.end() {
        .Some(.Finished) => "${all}complete",
        .Some(.Failed(page)) => "${all}broke off at page $page",
        _ => "${all}cancelled",
    }
}
```

[`12_download.blood`](examples/12_download.blood) prints this. It downloads two pages, and then four, of which the third does not exist:

```text
page 1
page 2
complete

page 1
page 2
broke off at page 3
```

## The rules for streams

1. **No function closes a queue it was given.** `out` may have other senders. Close it after the call if it has none.
2. **An item counts against the limit until its result is in `out`.** So a slow reader stops the intake, and never more than
   `limit` results are held back.
3. **The block of a map cannot fail.** Return a `Result`, as `fetch` does.
4. **A stage that stops early must close its queue.** Otherwise the stage before it waits for room forever.
5. **A cancel ends a map or a merge, and items that are inside are gone.** For a merge that hands the item back, use `merge_or_back`.

## The rules for bodies

1. **A writer must end in `end`.** The compiler refuses one that is dropped, so a reader never waits for an ending nobody will
   send.
2. **`end` never waits,** and the reader gets every chunk written before it.
3. **`write` returns the chunk if the reader left.** `reader_left()` waits for that, to stop work nobody wants. A `write` that is
   cancelled drops its chunk, so end the body with `Failed` then. `write_or_back` returns the chunk in both cases.
4. **`Failed` carries a number.** The two sides agree on what it means.

## If you know Tokio

| Tokio and `futures` | Here |
|---|---|
| `Stream`, `StreamExt::next` | A queue, `myaku.queue.recv` |
| `buffered(n)`, `buffer_unordered(n)` | `map_ordered`, `map_unordered`, with the same limit rule |
| `StreamExt::merge` | `merge`, which takes turns while both queues have items |
| `recv_many` returns 0 on a closed queue | `recv_batch` fails `Closed` |
| hyper's `Body`, or an `mpsc` of `Bytes` | `myaku.body`, whose ending cannot be forgotten |
