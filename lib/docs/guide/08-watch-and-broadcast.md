# Watch and broadcast

**Both send to many readers. A watch keeps the latest value, a broadcast keeps all of them, up to a limit.**

| | `myaku.watch` | `myaku.broadcast` |
|---|---|---|
| A reader gets | The newest value | Every value, in order |
| A slow reader | Skips the ones between | Is told how many it missed |
| A new reader | Sees the value there now | Hears what is sent from now on |
| Good for | Settings, state, progress | Events, chat, logs |

Sending never waits in either.

## Example

A setting and a news channel both change three times before anyone reads. The news channel keeps two values.

```blood
/// Counts how often a slow reader looks, and returns the last value it saw.
fn follow(mut setting: myaku.watch.Receiver<u64>) -> (u64, u64) needs { std.sys.Poll } {
    let looks: u64 = 0
    let last: u64 = 0
    loop {
        // Fails `Closed` only after the last value was seen.
        setting.changed() catch { _ => return (looks, last) }
        looks += 1
        last = setting.get()
    }
}
```

```blood
/// Reads until the end, and says where values are missing.
fn listen(news: myaku.broadcast.Receiver<u64>) -> Vec<str> needs { std.sys.Poll } {
    let heard: Vec<str> = []
    loop {
        let n = news.recv() catch {
            myaku.Lagged { missed } => { heard.push("missed $missed"); continue },
            _ => return heard,
        }
        heard.push("$n")
    }
}
```

Both in one loop:

```blood
/// A listener for both in one loop. A change fires the arm of a watch once, however many changes it was, so read
/// until nothing is new. The arm of a broadcast is ready on every wait while something is left, so read one.
fn both(mut setting: myaku.watch.Receiver<u64>, news: myaku.broadcast.Receiver<u64>) -> str needs { std.sys.Poll } fails { std.tasks.Cancelled } {
    let sel = myaku.Select.new()
    defer myaku.Select.close(move sel)
    let changed = setting.arm(mut sel)
    let arrived = news.arm(mut sel)
    let (last, sum, open) = (0u64, 0u64, 2u64)
    while open > 0 {
        let hit = sel.wait()?
        if hit == changed {
            let more = try { while setting.has_changed()? { last = setting.take() } }
            // Closed lasts too: turn the arm off, or it wins every wait from here on.
            if more is .Err(_) { sel.enable(changed, false); open -= 1 }
        } else if hit == arrived {
            sum += news.try_recv() catch {
                myaku.Lagged { .. } => .None,
                myaku.Closed { .. } => { sel.enable(arrived, false); open -= 1; .None },
            } ?? 0
        } else { sel.unhandled(hit) }
    }
    "last setting $last, sum of the news $sum"
}
```

The same loop when one of the two ends long before the other:

```blood
/// The news ends first, and the setting changes after that. The arm of the closed news has to be off by then: it
/// would win every wait, and the loop would end without the last setting.
fn news_ends_first() -> str needs { std.tasks.Tasks, std.sys.Poll } {
    let (setting, setting_rx) = myaku.watch.new<u64>(0)
    let news = myaku.broadcast.new<u64>(2)
    let news_rx = news.subscribe()
    let _ = try news.send(4)
    news.close()
    let line = scope {
        let listener = fork {
            let mine = setting_rx.share()
            defer mine.close()
            both(mut mine, news_rx) catch { std.tasks.Cancelled { .. } => "cancelled" }
        }
        // Time for the listener to see the end of the news and to wait again.
        let _ = try std.tasks.sleep(std.time.millis(100))
        let _ = setting.replace(9)
        setting.close()
        listener.join_ok()
    }
    setting_rx.close()
    news_rx.close()
    line
}
```

[`08_news.blood`](examples/08_news.blood) prints:

```text
watch: 1 look, last value 3
broadcast: missed 2, 3, 4
both: last setting 3, sum of the news 4
news ends first: last setting 9, sum of the news 4
```

- The watch reader looks once and has the last value. Three changes counted as one.
- The broadcast reader missed two of four values and is told so. Then it goes on with the oldest value that is left.
- The third line comes from a second watch reader, and from one that joined the news late and heard only the fourth value.
- In the last line the setting changed 100 ms after the news had ended, and the loop was still there to see it.

## The rules

1. **The last value always arrives.** `changed` fails `myaku.Closed` only after the reader has seen it.
2. **The value at the start counts as seen.** Call `mark_changed()` first if the reader has to act on it.
3. **`Lagged` is not the end.** The next `recv` gives the oldest value that is still kept.
4. **The arm of a watch wins once per change, that of a broadcast on every wait while something is left.** After the close,
   both are ready on every wait: turn the arm off, or leave the loop.
5. **Do not use a watch inside its own `with` or `modify` block.** That traps. Senders and readers wait while such a block runs, so
   keep it short.
6. **A reader that nobody closes still counts.** A broadcast keeps its last values for it, and `send` does not tell that nobody
   listens.
7. **`send` on a watch without readers fails and changes nothing.** `replace` always sets the value.

## If you know Tokio

| Tokio | Here |
|---|---|
| `borrow()` | `get()` for a copy, `with { v => ... }` to look in place |
| `borrow_and_update()` | `take()` |
| `send_modify`, `send_if_modified` | `modify { mut v => ...; true }`, where the answer says whether to wake readers |
| `has_changed()` fails as soon as the senders are gone | Only after the last value was seen |
| `broadcast::channel(n)` rounds `n` up to a power of two | `n` is exact |
| `RecvError::Lagged(n)` | `myaku.Lagged { missed }` |
