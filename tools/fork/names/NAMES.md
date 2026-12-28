# What std calls it

For people who know Rust or Tokio. Left is what you look for, right is the name to use here.

**How to read a name:** `std.text.upper` is a function of `str`, `std.Vec.try_pop` one of `Vec`, and so on. Call them with a dot:
`s.upper()`, `v.try_pop()`. A failure is not a `Result`: `f()?` passes it on, `f() ?? x` replaces it, `(try f()).ok()` makes it an
`Option`. `blood show NAME` prints a signature with its rules, and `blood map --sig 'std.Vec.*'` lists a type's functions.

`tools/fork/names/check.sh` looks up every name on this page that starts with `std.`, so none of them is a guess, and
`page.blood` beside it runs the forms that differ from what the left column suggests.
Rows marked **new** are in `std/extras/` and not in Blood as released.

## Text

| You look for | Use | Note |
|---|---|---|
| `to_uppercase`, `to_lowercase` | `std.text.upper`, `std.text.lower` | ASCII only: `std.text.ascii_upper_str`, `std.text.ascii_lower_str` |
| `a + b`, `format!` | `"$a and ${b.len()}"`, `std.text.concat` | `+` does not take text |
| `to_string()`, `to_owned()` | `.clone()` for text, `std.text.show` for a value | |
| `s.find(x)` as an `Option` | `(try s.find(x)).ok()` | `std.text.find` fails when there is none |
| `splitn(n, sep)` | `std.text.splitn` | The separator comes first, the count second |
| `split_once`, `strip_prefix` | `std.text.split_once`, `std.text.strip_prefix` | They fail when there is none |
| `parts.join(",")` | `std.text.join` | `std.text.join(parts, ",")` |
| `s.slice(a, b)`, `&s[a..b]` | `s[a..b]` | Traps inside a character: `std.text.floor_char_boundary` |
| `s.as_bytes()` | Pass the text itself | A `str` is taken where `[u8]` is wanted; `std.bytes.of_str` copies |
| `String::from_utf8`, `_lossy` | `std.text.from_utf8`, `std.text.from_utf8_lossy` | From a slice: `std.text.from_utf8_slice` |
| `char::from_u32`, `c as u32` | `std.text.from_scalar` | `std.text.chars` gives each character as a `u32` |
| `String::with_capacity`, `write!` | `std.text.Builder` | |

## Numbers and bytes

| You look for | Use | Note |
|---|---|---|
| `"7".parse::<u64>()` | `std.num.parse_u64`, `std.num.parse_i64`, `std.num.parse_f64` | Another base: `std.num.parse_u64_radix` |
| `u64::MAX` | `std.u64.MAX` | |
| `u16::MAX as u64` | `std.u16.MAX_U64`, `std.u8.MAX_U64` | **new**; `std.u32.MAX_U64` |
| `x as u32` | `x.to_u32()` | It cuts silently; compare with the maximum first |
| `u128` product | `std.u64.Wide` | **new**: compares, orders and hashes |
| `min`, `max`, `clamp` | `std.num.min`, `std.num.max`, `std.num.clamp` | |
| `memchr` | `std.bytes.find_byte_opt` | `std.bytes.find_byte` answers the end of the range when there is none |
| `a.cmp(&b)` on byte slices | `std.bytes.cmp` | |
| `a.eq_ignore_ascii_case(b)` | `std.text.eq_ignore_ascii_case` | `std.bytes.eq_ignore_ascii_case` takes a range too |
| `to_be_bytes`, `from_be_bytes` | `std.Vec.push_u32_be`, `std.bytes.load_u32_be` | The same for 16, 24 and 64 bits, and `_le` |
| `hex::encode`, `hex::decode` | `std.enc.hex_str`, `std.enc.hex_decode_vec` | Base 64: `std.enc.base64_str`, `std.enc.base64_decode_vec` |
| `uuid.as_bytes()`, `Uuid::from_bytes` | `std.Uuid.to_bytes`, `std.Uuid.from_bytes` | **new** |

## Lists

| You look for | Use | Note |
|---|---|---|
| `v.pop()` as an `Option` | `std.Vec.try_pop` | `std.Vec.pop` fails when the list is empty; so `while v.try_pop() is .Some(x)` |
| `v.remove(i)`, `v.insert(i, x)` | `std.Vec.try_remove`, `std.Vec.insert` | `insert` fails past the end |
| `v.get(i)` | `std.Vec.get_view`, `std.Vec.get_cloned` | `v[i]` traps past the end |
| `v.resize(n, x)` | `std.Vec.resize` | **new** |
| `extend_from_slice` | `std.Vec.extend_from_slice` | **new**; a whole `Vec`: `std.Vec.append_cloned`, or `std.Vec.append_move` to empty it |
| `slice.contains(&x)` | `std.slice.contains` | **new**; also for a fixed array |
| `iter().position(..)` | `std.Vec.find_index` | |
| `vec![x; n]` | `std.Vec.filled` | |
| `for x in &v` | `for i in 0..v.len()` or `std.Vec.for_each` | |
| `iter().map(..).collect()` | `std.Vec.map`, `std.Vec.filter`, `std.Vec.fold` | |
| `drain(..n)` | `std.Vec.drop_front` | For a queue use `std.VecDeque` |
| `a.as_slice()` on an array | Pass the array itself | |
| `HashMap<[u8; 16], V>`, `{:?}` of an array | Works | **new**, for 2, 4, 6, 8, 12, 16, 20, 24, 32, 48 and 64 items; otherwise `std.slice.hash`, `std.slice.cmp` |

## Maps and sets

| You look for | Use | Note |
|---|---|---|
| `HashMap`, `HashSet` | `Map`, `Set` | They keep the order of insertion until a removal. Keys a stranger chooses: `std.SecureMap` |
| `contains_key` | `std.Map.contains`, `std.BTreeMap.contains` | |
| `m.get(&k)` | `std.Map.get_view`, `std.Map.lookup` | `lookup` clones; `std.Map.get` fails when there is none |
| `m.insert(k, v)` that returns the old value | `std.Map.replace` | `insert` returns nothing |
| `entry(k).or_insert_with(..)` | `std.Map.get_or_insert_with`, `std.Map.update_or_insert` | Change a value in place: `std.Map.modify` |
| `for (k, v) in &m` | `std.Map.for_each`, `std.Map.entries` | Sorted: `std.BTreeMap.for_each`, `std.BTreeMap.entries_cloned` |
| `for x in &set` | `std.Set.for_each`, `std.Set.items` | Sorted: `std.BTreeSet.to_vec_cloned` |
| `range(a..b)` | `std.BTreeMap.range_cloned`, `std.BTreeMap.for_each_range` | |
| A map or a set as a key, or in a hashed state | Works | **new** for `Map`, `Set`, `std.OrderedMap`, `std.BTreeMap`, `std.BTreeSet` and `std.VecDeque` |
| `BinaryHeap` with `Reverse` | `std.BinaryHeap`, `std.Reverse` | |

## Options, results and values

| You look for | Use | Note |
|---|---|---|
| `a.or(b)` for options | `if a.is_some() { a } else { b }` | `??` wants a plain value on its right |
| `ok_or`, `unwrap_or` | `std.Option.ok_or`, `std.Option.unwrap_or` | |
| `Result<(), E>` compared | Works | **new**: `()` compares, orders, hashes and has a default |
| `panic!`, `expect` in a test | `let .Some(x) = o else { fail .. }` | |
| `mem::take`, `mem::replace`, `mem::swap` | `std.mem.take`, `std.mem.replace`, `std.mem.swap` | |
| `drop(x)` | The end of the scope, or a function that takes `move x` | A `linear` value must be handed to the function that ends it, such as `std.sync.Shared.release` |
| `Arc<T>` | `std.sync.Shared` | `std.sync.Shared.share` is `clone`; each kind has its own end: `std.sync.Shared.release`, `std.sync.Shared.release_atomic`, `std.sync.Shared.release_mutex` |

## Time

| You look for | Use | Note |
|---|---|---|
| `Duration::from_micros` | `std.time.micros` | **new** |
| `from_secs`, `from_millis`, `from_nanos` | `std.time.seconds`, `std.time.millis`, `std.time.nanos` | `nanos` takes a `u64`, the others an `i64` |
| `d.as_millis()` | `d.ns / 1_000_000` | |
| `Instant::now()` | `std.sys.Clock.now` | Nanoseconds. A span: `std.time.Timer.start`, `std.time.Timer.elapsed_ms` |
| `SystemTime::now()` | `std.sys.Clock.wall` | `std.time.format_rfc3339`, `std.time.parse_rfc3339` |

## Files, programs and input

| You look for | Use | Note |
|---|---|---|
| `fs::read_to_string`, `fs::write` | `std.sys.Fs.read_text`, `std.sys.write_text` | Bytes: `std.sys.Fs.read`, `std.sys.Fs.write` |
| A write that survives a crash | `std.sys.Fs.write_durable` | `std.sys.Fs.write_atomic` replaces the file whole and does not sync |
| `create_dir_all`, `read_dir` | `std.sys.Fs.make_dir_all`, `std.sys.Fs.list` | |
| `env::var`, `env::args` | `std.sys.Env.var`, `std.sys.Env.arg` | `arg(0)` is the first argument, not the program |
| `Command::output` | `std.sys.run_bytes`, `std.sys.Process.run` | |
| `exec` | `std.sys.exec_replace` | Text arguments only |
| `println!`, `eprintln!` | `std.sys.Stdio.write_out`, `std.sys.Stdio.eprintln` | |
| `rand::random` | `std.sys.Random.bytes`, `std.rand.Rng` | |

## Tasks

| You look for | Use | Note |
|---|---|---|
| `tokio::spawn` | `fork { .. }` inside `scope { .. }` | The scope ends when its tasks have |
| `JoinHandle` | `std.tasks.Task.join`, `std.tasks.Task.join_ok` | `std.tasks.Task.cancel` for `abort` |
| `JoinSet`, tasks that come and go | `std.tasks.TaskSet`, `std.tasks.Spawner` | |
| The runtime | `provide { std.tasks.FiberTasks } { .. }` | Threads instead: `std.tasks.PoolTasks` |
| `Builder::worker_threads` | `std.tasks.configure`, or `BLOOD_FIBER_WORKERS` | `std.tasks.schedulers` answers how many |
| `spawn_blocking` | `std.tasks.blocking` | |
| `time::sleep` | `std.tasks.sleep` | `std.sys.Clock.sleep` holds the thread |
| `time::timeout` | `std.tasks.with_deadline` | It takes a point in time, not a span; `std.sync.wait_clock_ns` is now |
| `CancellationToken` | `std.tasks.CancelSource`, `std.tasks.with_cancel` | |
| `yield_now` | `std.tasks.checkpoint` | It gives way every so many calls, and fails when the scope is cancelled |
| `task_local!` | `std.tasks.LocalKey`, `std.tasks.with_local` | A `u64` for each key |
| `LocalSet`, a task that stays on its thread | `std.tasks.pinned` | |
| `time::pause`, `time::advance` | `std.tasks.clock_pause`, `std.tasks.clock_advance` | |
| `RuntimeMetrics`, `Handle::dump` | `std.tasks.runtime_stats`, `std.tasks.dump_tasks` | |

## Waiting and sharing

| You look for | Use | Note |
|---|---|---|
| `mpsc::channel(n)`, `Channel::bounded` | `std.sync.Channel.new` | `std.sync.Channel.unbounded` |
| `Sender::clone` | `std.sync.Channel.sink`, `std.sync.Sink.share` | |
| `oneshot` | `std.sync.Channel.new` with room for one | |
| `mutex.lock()` | `std.sync.Mutex.with`, `std.sync.Shared.with_mutex` | The lock is held for a block; there is no guard. `std.sync.Mutex.with_try` when the block can fail |
| `Semaphore::acquire` | `std.sync.Semaphore.with_permit`, `std.sync.Semaphore.acquire` | |
| `Notify::notify_waiters` | `std.sync.WaitFlag` | It stays set |
| `Barrier`, `WaitGroup` | `std.sync.Barrier`, `std.sync.Latch` | |
| `select!` | `race { .. }`, or `std.sync.wait_any` in a loop | `wait_any` prefers the first source that is ready |
| `fetch_max`, `fetch_min` | `std.sync.Atomic.fetch_max`, `std.sync.Atomic.fetch_min` | **new** |
| `compare_exchange` | `std.sync.Atomic.compare_exchange` | It returns a pair: the value before, and whether it was stored |
| `watch`, `broadcast`, `RwLock`, `OnceCell` | Not in std | A library on top of these |

## What stays different

| Wish | Why it is not here |
|---|---|
| `to_upper`, `join` on a list, `contains_key`, `bounded` | The function exists under one name, and a second name would be a second thing to learn |
| `for` over a set or a sorted map | It would need the language to know the type; walk a copy or use `for_each` |
| An order for maps | A map has no natural order. Compare its sorted entries |
| Arguments of `exec` that are not text | A change to the function that starts programs, not a small addition |
| JSON for `Uuid` and `VecDeque` | It would fix one written form for everyone. Write the text of the id, or a `Vec` |
