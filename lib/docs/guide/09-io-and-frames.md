# Bytes and frames

**`myaku.io` works on any byte stream.** A reader is a block that appends bytes to a buffer and returns how many, 0 at the end. A
writer is a block that takes bytes. So the same call works on a socket, a pipe, or a script in a test.

| You want | Use |
|---|---|
| Two connected ends in memory | `myaku.io.pipe` |
| Messages with a length in front | `FrameReader`, `FrameWriter` |
| Exactly N bytes | `read_exact` |
| To copy one way | `copy`; `Copier` if it may be cut |
| To copy both ways | `TwoWay` |

## Example: a frame that arrives in two halves

The reader gives up after `limit`, in the middle of a frame:

```blood
/// Waits up to `limit` for a frame. The part of a frame that has arrived stays in `frames`.
fn frame_within(mut frames: myaku.io.FrameReader, from: myaku.io.PipeEnd, limit: std.time.Duration) -> str needs { std.sys.Poll } {
    let frame = std.bytes.Bytes.new()
    let got = myaku.time.timeout(limit) {
        frames.read_frame({ buf, max => from.read(mut buf, max)? }, mut frame) catch { _ => false }
    }
    if got == .Some(true) { frame.to_str() catch { std.Malformed { .. } => "not text" } } else { "no whole frame, ${frames.unread()} bytes kept" }
}
```

```blood
/// Reads one frame that arrives in two halves, under a limit that is too short for the first try.
fn in_two_halves(a: myaku.io.PipeEnd, b: myaku.io.PipeEnd) -> Vec<str> needs { std.sys.Poll } fails { myaku.Closed, std.tasks.Cancelled } {
    let frames = myaku.io.FrameReader.new(myaku.io.FrameFormat {})
    // Four bytes of length, then the text: the default format.
    a.write([0, 0, 0, 5])?
    a.write(b"he")?
    let first = frame_within(mut frames, b, std.time.millis(100))
    a.write(b"llo")?
    let second = frame_within(mut frames, b, std.time.seconds(5))
    [first, second]
}
```

## Example: a client, a relay and a server

The server answers every frame:

```blood
/// Answers each frame with its length, until the other side is done.
fn serve(client: myaku.io.PipeEnd) needs { std.sys.Poll } fails { myaku.Closed, myaku.io.BadFrame, std.tasks.Cancelled } {
    let frames = myaku.io.FrameReader.new(myaku.io.FrameFormat { max_len: 1024 })
    let answers = myaku.io.FrameWriter.new(myaku.io.FrameFormat {})
    let frame = std.bytes.Bytes.new()
    while frames.read_frame({ buf, max => client.read(mut buf, max)? }, mut frame)? {
        answers.write_frame({ data => client.write_some(data)? }, "got ${frame.len()} bytes")?
    }
    client.finish()
}
```

The relay copies both ways. When one side ends, it tells the other, and the opposite direction goes on:

```blood
/// Copies both ways until both streams have ended.
fn relay(a: myaku.io.PipeEnd, b: myaku.io.PipeEnd) needs { std.sys.Poll } fails { myaku.Closed, std.tasks.Cancelled } {
    let both_ways = myaku.io.TwoWay.new()
    let _ = both_ways.copy_pipes(a, b)?
}
```

```blood
/// Client, relay and server at the same time. The client sends and reads at the same time too: with pipes this small,
/// sending everything first would fill the way back and hang. If one of them fails, `all` cancels the others.
fn all_four(client: myaku.io.PipeEnd, near: myaku.io.PipeEnd, far: myaku.io.PipeEnd, server: myaku.io.PipeEnd, lines: Vec<str>) -> Vec<str> needs { std.tasks.Tasks, std.sys.Poll } fails { myaku.Closed, myaku.io.BadFrame, std.tasks.Cancelled } {
    let (_, _, _, answers) = all { serve(server)?, relay(near, far)?, send_lines(client, lines)?, read_answers(client)? }
    answers
}
```

[`09_frames.blood`](examples/09_frames.blood) prints:

```text
no whole frame, 6 bytes kept
hello
got 2 bytes
got 35 bytes
```

The first two lines are the two halves: the first try keeps the 6 bytes it has, and the second goes on with them. The pipes of the relay
hold 16 bytes, so the longer line crosses them in pieces.

## The rules

1. **A read that is cut takes nothing.** `FrameReader`, `Copier` and `TwoWay` keep what they hold, and the next call goes on. So all of them can
   run under a [timeout](04-deadlines.md).
2. **Two calls do not say how far they came:** `PipeEnd.write` and `copy`. Use them where a cut ends the stream. To go on after a
   cut, use `write_some` or a `Copier`.
3. **After a failed `write_frame` the frame belongs to the writer.** Call `flush()` to go on, and do not hand the frame in again.
4. **Set `max_len`.** The length comes from the other side. A longer frame fails `BadFrame`, and the stream cannot be read after that.
   The default is 8 MiB.
5. **Read and write at the same time when both sides can be full.** A client that sends everything before it reads hangs as soon as
   the answers fill the way back.
6. **In a select, read with `try_read` and write with `try_write`.** The arm of a pipe that has room is ready on every wait, so
   turn it off while there is nothing to write.

`FrameFormat` says where the length stands, how many bytes it has and in which order. The default is 4 bytes, highest byte first.

## If you know Tokio

| Tokio | Here |
|---|---|
| `duplex(n)` | `myaku.io.pipe(n)` |
| `AsyncRead`, `AsyncWrite` | Two blocks, one that reads and one that writes |
| `write_all`, `write` | `write`, `write_some` |
| `copy`, `copy_bidirectional` | `copy`, `TwoWay` |
| `LengthDelimitedCodec` | `FrameFormat`, with `FrameReader` and `FrameWriter` |
| `shutdown()` | `finish()` |
