# Queues

**Start with `std.sync.Channel`.** It is bounded or unbounded, with many senders and many receivers. Myaku adds a receive that names a
cancel, a queue whose senders can do more, and a channel for one answer.

| You want | Use |
|---|---|
| A queue between tasks | `std.sync.Channel`, read with `myaku.queue.recv` |
| To take a place before making the item, to get an item back, a weak sender, to hear that the reader left | `myaku.queue.bounded` |
| One answer to one question | `myaku.oneshot` |
| Every reader to get every value, or only the latest one | [Watch and broadcast](08-watch-and-broadcast.md) |
| Chunks of bytes that end as finished or failed | `myaku.body` |

## Example: a place first, then the item

```blood
/// Makes a report only when there is a place for it, so none is made for nothing. Returns how many it sent.
fn produce(reports: myaku.queue.Tx<str>) -> u64 needs { std.sys.Poll } {
    let made: u64 = 0
    loop {
        // Waits while the queue is full. Fails `Closed` once the reader wants no more.
        let place = reports.reserve() catch { myaku.Closed { .. } => break, std.tasks.Cancelled { .. } => break }
        made += 1
        let _ = place.send("report $made")
    }
    made
}
```

The reader stops the sender without losing anything:

```blood
/// Reads three reports, asks for no more, and reads what is on its way.
fn read_some(reports: myaku.queue.Rx<str>) -> Vec<str> needs { std.sys.Poll } {
    let got: Vec<str> = []
    loop {
        let report = reports.recv() catch { myaku.Closed { .. } => break, std.tasks.Cancelled { .. } => break }
        got.push(move report)
        // From here on `reserve` fails. What was sent or has a place still arrives.
        if got.len() == 3 { reports.close_sending() }
    }
    got
}
```

## Example: a question with one answer

The handle for the answer travels with the question:

```blood
/// A question carries the handle for its answer. Dropping that handle unused is a compile error.
pub struct Question { pub n: u64, pub reply: myaku.oneshot.Sender<u64> }
```

```blood
fn square_all(questions: std.sync.Receiver<Question>) needs { std.sys.Poll } {
    loop {
        let q = myaku.queue.recv<Question>(questions) catch { myaku.Closed { .. } => break, std.tasks.Cancelled { .. } => break }
        let Question { n, reply } = move q
        let _ = reply.send(n * n)
    }
}
```

```blood
fn ask(to: std.sync.Channel<Question>, n: u64) -> Option<u64> needs { std.sys.Poll } {
    let (reply, answer) = myaku.oneshot.new<u64>()
    match move to.send(Question { n, reply }) {
        .Ok(_) => (),
        // Nobody reads questions any more. The handle came back, so give it up, and `recv` below fails.
        .Err(std.sync.SendError.Closed { item }) => unasked(move item),
        .Err(std.sync.SendError.Full { item }) => unasked(move item),
    }
    (try answer.recv()).ok()
}
```

## Example: a send that gives up

```blood
/// Sends into a full queue under a limit. The item comes back with the failure.
fn give_up(tx: myaku.queue.Tx<str>, item: str) -> str needs { std.sys.Poll } {
    let sent = myaku.time.timeout(std.time.millis(100)) { tx.send_or_back(item.clone()) }
    match move sent {
        .Some(.Err(myaku.queue.Unsent.Cancelled { item })) => "not sent: $item",
        .Some(.Err(myaku.queue.Unsent.Closed { item })) => "closed: $item",
        .Some(.Ok(_)) => "sent",
        .None => "lost",
    }
}
```

[`06_places.blood`](examples/06_places.blood) prints:

```text
every report made arrived: true, in order: true
12 squared: 144
sent
not sent: second
```

The last two lines are two sends into a queue of one. The second finds it full, and gets its item back when the time is up.

## The rules

1. **`myaku.queue.recv` tells "closed" and "cancelled" apart.** The plain `recv` of a std channel says `ChannelClosed` for both, and hands
   out queued items in a cancelled scope. In a loop, that reads as the wrong end. std's own `recv_cancel` also names the cancel.
2. **A receive that fails has taken nothing.** An item that was handed over is returned, also if the cancel came meanwhile.
3. **A send that is cut drops its item, unless you ask for it back.** `send` is for items you can lose. `send_or_back` returns the item, and so
   does `try_send`.
4. **Closing is a call.** A reader sees the end when the last sender is closed, so give up every `Tx`, `Sink` and share of them. A handle that
   must be used and is forgotten is a compile error.
5. **`with_receiver` closes the queue at its end,** if no other receiver is left. `lend_receiver` leaves it open.

## If you know Tokio

| Tokio | Here |
|---|---|
| `mpsc::channel(n)` | `std.sync.Channel.new(n)`, or `myaku.queue.bounded(n)` |
| `mpsc::unbounded_channel()` | `std.sync.Channel.unbounded()`, or `myaku.queue.unbounded()` |
| `Sender::reserve`, `Permit::send` | `Tx.reserve`, `Slot.send` |
| `Receiver::close` | `Rx.close_sending` |
| `WeakSender` | `Tx.downgrade`. `myaku.queue.weak` on a std channel holds the queue open until `clear()` |
| `oneshot::Sender` dropped unused | `abandon()`, and the compiler asks for it |
