# Kept thread addresses

A task that waits may go on running on another thread. An address of a thread-local variable that it made before the
wait then belongs to the wrong thread: a write through it corrupts that thread's allocator. These checks find such
addresses. Linux x86-64 only.

| Command | Does | Time |
|---|---|---|
| `tls-scan/check.sh <input>...` | all of the next three | 1 min |
| `tls-scan/run.sh <input>...` | scans the machine code of objects, archives, programs, or the std archives of a toolchain folder | 15 s an archive |
| `tls-src-check.sh [--ids]` | reads `std/` for a `rt_tls_addr` result kept in a local. With `--ids` also thread ids, which are such addresses too | 8 s |
| `tls-scan/test.sh` | both checks against `seeds/`, code whose answer is known | 5 s |
| `tls-scan/fuzz.sh <scratch>` | the scan against random C programs that really change threads | 20 s a seed |
| `tls-scan/fuzz-src.py <scratch> [first] [last]` | the source check against random functions made of branches, loops and jumps | 10 s for 1,000 |

Exit 0: nothing found. 1: findings. 2: the input, or the allow list, is no good.

## Reading a finding

    KEPT  std.os.close: address of __blood_rt_tls made at +0x36, kept across the call at +0xb5 to std.rt.fiber_fd_forget, then at +0xc3 memory behind it, from %r12
          may wait: std.rt.fiber_fd_forget -> std.rt.fiber_wake -> std.rt.fiber_det_ready -> ... -> a call through a pointer

Offsets count from the start of the function; `objdump -d` shows the place. `argument %rsi` in place of an address
means that a caller passed it in. A program needs `blood build --symbols` for names; scan nothing else. Without
them the scan prints addresses, and the rules and the allow list that go by a function's name do not hold: a program without names shows
false findings. The code is the same with names, so build it once more with `BLOOD_KEEP_SYMS=1` for the scan.

## What counts

- **An address, not an offset.** `mov x@gottpoff(%rip),%rbx` is the same on every thread and may be kept.
- **A use.** An address that is only overwritten or restored for the caller is no finding. Reading or writing through
  it, comparing, storing, passing and returning it are. So is an atomic exchange that expects or writes it, as a lock
  does with an owner word that holds a thread id, and a distance from it.
- **`std.rt.lock_owner_id()` is no address.** It answers a task's own number, which stays true after a move, and the
  thread's id only outside a task. An owner word that is compared after a wait takes it in place of `current_tid`.
- **Nor is what is held where no task runs.** After `std.rt.det_sched_slot()` answered 0, or its word for the scheduler's own turn is not 0,
  the scan drops the addresses it follows on that way: such code stays on its thread. That is how `fiber_self_id` looks when it is copied into its caller.
- **A kept address that is passed on is one finding, at the caller.** It is not followed into the callee, so mend or allow the caller and scan again.
- **Code without a symbol** is reported as `code before <the next symbol>`, not under the function in front of it.
- **The reload rule does not end this.** It makes every read in the source a read in the machine code. One read whose
  address is used on a fast path and again behind its slow path is still kept across the slow path's call.
- **A call that can wait.** One that reaches a call through a pointer, as the task switch is, or a Blood function that
  is not in the input. A C function cannot: a task with a C frame below it stays on its thread. `--every-call` lists the
  rest, which are not wrong.

## The allow list

`allow.txt` takes at most 10 functions, each with a count and a reason. The reason says why the task cannot be on
another thread by then. If the code can read the address again, change the code instead.
A program that is scanned keeps a list of its own functions in its own repository and hands it over with `--also`, in the same form.

## What the scan does not see

- A value read through the address and kept, such as the scheduler's address in `TLS_DET_SCHED`.
- An address stored in the heap or in a struct on the stack, and read back by another function.
- The arguments of a jump through a pointer, and those passed on the stack, from the seventh on.
- An address in the upper half of a vector that is taken out of it by an extract, or that comes in as the second source
  of an instruction that joins two vectors (`vpextrq`, `vmovlhps`).
- The source check matches names, not types. It does not follow an address through a struct, a tuple or a closure. In
  `f(tls, g())` it does not see that `g` waits before `f` uses `tls`. It also names an address whose use no path reaches, as behind a
  `match` whose arms all leave.
