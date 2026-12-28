# Tokio tests that are not translated

This list covers the files about channels, locks, notifications, task sets, time, Tokio's macros and in-memory I/O. In
every other file of this folder the head says what was left out.

The head of each file gives the reason for each test in a sentence of its own. Here the tests are grouped by kind of
reason. `tests/scripts/dropped.py` fails if this list and the heads do not name the same tests, or if a count is wrong.

| Reason | Tests |
|---|---|
| A waker runs code of its own | 15 |
| It measures or names what a macro builds | 16 |
| A value runs no code when it is cloned or dropped, and stays in its cell | 16 |
| The number cannot be too large | 9 |
| The compiler refuses the mistake | 12 |
| There is no blocking call to misuse | 6 |
| There is no such call, setting or property | 18 |
| It would repeat a test that is there | 7 |
| All | 99 |

## A waker runs code of its own

Tokio lets a test write the waker, so it can panic, use the channel again, or have its owners counted. A wake here is
a signal from the standard library. It runs no code of the caller, and nothing about it can be counted or swapped.

- `semaphore_batch_tests.blood`: release_permits_at_drop
- `sync_barrier_tests.blood`: panicking_waker_does_not_break_barrier
- `sync_broadcast_tests.blood`: broadcast_sender_closed_in_waker, send_in_waker_drop
- `sync_mpsc_tests.blood`: dropping_rx_drops_sender_wakers_outside_lock, release_waker_on_rx_drop, permit_send_panicking_rx_waker
- `sync_notify_tests.blood`: notify_in_drop_after_wake, test_waker_update
- `sync_oneshot_tests.blood`: drops_tx_task_on_send_with_panicking_rx_waker
- `sync_semaphore_tests.blood`: close_drops_wakers_outside_lock
- `task_join_set_tests.blood`: replace_parent_waker_drops_outside_lock
- `time_interval_tests.blood`: stream_with_interval_poll_tick_no_waking
- `time_sleep_tests.blood`: drop_from_wake, drop_from_waker_drop

## It measures or names what a macro builds

`join!`, `select!` and `#[tokio::test]` are macros, and these tests look at the size of the future they build, at
their grammar or at their arguments. Here the same things are functions and blocks of the language. There are no
future values.

- `macros_join_tests.blood`: join_size, join_size_biased, a_different_future_is_polled_first_every_time_poll_fn_is_polled
- `macros_rename_tests.blood`: crate_rename_test, crate_path_test
- `macros_select_tests.blood`: struct_size_1, struct_size_2, struct_size_3, cfg_disabled_branch_has_no_future_or_output_storage, cfg_disabled_branch_forms_do_not_resolve
- `macros_test_tests.blood`: unused_braces_test, issue_5243::foo, test_macro_should_handle_the_name_if_provided
- `macros_try_join_tests.blood`: try_join_size, try_join_size_biased, a_different_future_is_polled_first_every_time_poll_fn_is_polled

## A value runs no code when it is cloned or dropped, and stays in its cell

There are no destructors that a test could count, and a type cannot say how it is cloned. A cell or a lock is shared
by handles that are given up one by one, and none of them can take the value out.

- `sync_broadcast_tests.blood`: panic_in_clone, unconsumed_messages_are_dropped
- `sync_mpsc_tests.blood`: drop_all_elements_during_panic
- `sync_once_cell_tests.blood`: drop_cell, drop_cell_new_with, drop_into_inner, drop_into_inner_new_with
- `sync_rwlock_tests.blood`: into_inner
- `sync_set_once_tests.blood`: drop_cell, drop_cell_new_with, drop_into_inner, drop_into_inner_new_with, into_inner_int_empty_setonce, get_mut_uninit, get_mut_and_mutate, get_mut_from

## The number cannot be too large

Tokio keeps some bits of a count for itself and refuses a number above its limit. A semaphore here counts in a `u64`,
and any `u64` is allowed.

- `semaphore_batch_tests.blood`: validates_max_permits, try_acquire_validates_max_permits, acquire_validates_max_permits, acquire_validates_top_bit_permits
- `sync_semaphore_owned_tests.blood`: acquire_many_owned_exceeds_maxpermits, acquire_many_owned_top_bit_exceeds_maxpermits
- `sync_semaphore_tests.blood`: panic_when_exceeds_maxpermits, acquire_many_exceeds_maxpermits, acquire_many_top_bit_exceeds_maxpermits

## The compiler refuses the mistake

The test makes a mistake that panics when it runs: a call outside of a runtime, or a wait on a side that is used up.
Here such code does not compile, so there is nothing to run.

- `sync_mpsc_tests.blood`: recv_timeout_panic
- `sync_oneshot_tests.blood`: close_try_recv_poll, receiver_is_terminated_send, receiver_is_terminated_drop, receiver_is_terminated_rx_close
- `task_join_set_tests.blood`: spawn_local::panic_outside_any_runtime, spawn_local::panic_in_multi_thread_runtime
- `task_tracker_tests.blood`: spawn_local::panic_outside_any_runtime, spawn_local::panic_in_multi_thread_runtime
- `time_panic_tests.blood`: timeout_panic_caller, timeout_at_panic_caller
- `time_sleep_tests.blood`: creating_sleep_outside_of_context

## There is no blocking call to misuse

Tokio has two forms of these calls, and the blocking one must panic inside the runtime. Here there is one form: it
parks the task, whatever task it is.

- `sync_mpsc_tests.blood`: blocking_recv_async, blocking_send_async
- `sync_semaphore_tests.blood`: blocking_acquire_in_async_context, blocking_acquire_many_in_async_context, blocking_acquire_owned_in_async_context, blocking_acquire_many_owned_in_async_context

## There is no such call, setting or property

The test is about something that Myaku and the standard library do not offer. The head of the file says what to use,
where there is something.

- `io_copy_bidirectional_tests.blood`: copy_bidirectional_with_sizes_panics_on_zero_a_to_b_buffer, copy_bidirectional_with_sizes_panics_on_zero_b_to_a_buffer
- `sync_cancellation_token_tests.blood`: cloned_cancellation_tokens_have_same_hash, different_cancellation_tokens_have_different_hash
- `sync_mutex_owned_tests.blood`: debug_format
- `sync_mutex_tests.blood`: debug_format, mutex_debug
- `sync_notify_tests.blood`: notify_multi_notified_last, notified_multi_notify_last_drop
- `sync_rwlock_tests.blood`: exhaust_reading, zero_max_readers, zero_max_readers_const, try_downgrade_map
- `sync_semaphore_tests.blood`: permit_semaphore
- `test_clock_tests.blood`: resume_lets_time_move_forward_instead_of_resetting_it, can_pause_after_resume, resuming_time_when_not_frozen_panics
- `time_panic_tests.blood`: resume_panic_caller

## It would repeat a test that is there

What makes the source test different does not exist here, and the rest of it is the same as a test that is translated.

- `io_mem_stream_tests.blood`: wake_reader_on_write_vectored_outside_lock
- `task_join_set_tests.blood`: spawn_local::local_set::spawn_then_join_next, spawn_local::local_set::spawn_then_shutdown, spawn_local::local_set::spawn_then_drop, spawn_local_on::local_runtime::spawn_then_join_next
- `time_panic_tests.blood`: pause_panic_caller
- `time_pause_tests.blood`: pause_time_in_task
