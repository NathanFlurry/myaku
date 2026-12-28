# Correct code that looks like kept code. The scan must find nothing here.
	.text
	.macro fn name
	.globl "\name"
	.type "\name", @function
"\name":
	.endm

# The owner of a lock, as `std.rt.fiber_self_id` gives it and the compiler copies it into its callers: the task's own number,
# or the thread's address where no task runs. Kept across a wait in both forms of the question.
fn blood$std.rt.det_sched_slot
	mov slot@GOTPCREL(%rip),%rax
	mov (%rax),%rax
	ret

fn blood$seed.owner
	push %rbx
	push %r13
	sub $24,%rsp
	mov %rdi,%r13
	mov %fs:0,%rbx
	call "blood$std.rt.det_sched_slot"
	test %rax,%rax
	je 1f
	cmpq $0,0x20(%rax)
	je 2f
1:	mov %rbx,8(%rsp)
	jmp 3f
2:	mov 0x18(%rax),%rax
	mov %rax,8(%rsp)
3:	call "blood$wait"@PLT
	mov 8(%rsp),%rcx
	cmp %rcx,8(%r13)
	add $24,%rsp
	pop %r13
	pop %rbx
	ret

fn blood$seed.owner_turned
	push %rbx
	push %r13
	mov %rdi,%r13
	mov %fs:0,%rbx
	call "blood$std.rt.det_sched_slot"
	test %rax,%rax
	jne 2f
1:	call "blood$wait"@PLT
	cmp %rbx,8(%r13)
	jmp 3f
2:	cmpq $0,0x20(%rax)
	jne 1b
3:	pop %r13
	pop %rbx
	ret

# Read again after the call.
fn blood$seed.reload
	push %rbx
	mov %fs:0,%rbx
	add tls_words@gottpoff(%rip),%rbx
	mov 8(%rbx),%rax
	call "blood$wait"@PLT
	mov %fs:0,%rbx
	add tls_words@gottpoff(%rip),%rbx
	mov 8(%rbx),%rax
	pop %rbx
	ret

# The same with the two instructions of the reload rule: the offset, then the thread pointer.
fn blood$seed.reload_fresh
	push %rbx
	mov tls_words@gottpoff(%rip),%rbx
	add %fs:0,%rbx
	mov 8(%rbx),%rax
	call "blood$wait"@PLT
	mov tls_words@gottpoff(%rip),%rbx
	add %fs:0,%rbx
	mov 8(%rbx),%rax
	pop %rbx
	ret

# Read again from the slot it was in before.
fn blood$seed.reload_slot
	sub $24,%rsp
	mov %fs:0,%rax
	mov %rax,8(%rsp)
	call "blood$wait"@PLT
	mov %fs:0,%rax
	mov %rax,8(%rsp)
	mov 8(%rsp),%rcx
	mov (%rcx),%rax
	add $24,%rsp
	ret

# What is kept is the offset of the variable: it is the same on every thread. This is most of a release build.
fn blood$seed.offset
	push %rbx
	mov tls_words@gottpoff(%rip),%rbx
	mov %fs:8(%rbx),%rax
	call "blood$wait"@PLT
	mov %fs:8(%rbx),%rax
	mov %fs:0,%rcx
	mov 8(%rcx,%rbx),%rax
	pop %rbx
	ret

# What is kept is a value read through the address.
fn blood$seed.value
	push %rbx
	mov %fs:0,%rax
	mov 8(%rax),%rbx
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
	pop %rbx
	ret

# A C function does not switch tasks, nor does a Blood function that calls nothing.
fn blood$seed.c_call
	push %rbx
	mov %fs:0,%rbx
	call getpid@PLT
	call "blood$seed.leaf"
	mov 8(%rbx),%rax
	pop %rbx
	ret
fn blood$seed.leaf
	lea 1(%rdi),%rax
	ret

# Two addresses from the helper: the second call to it does not wait.
fn blood$seed.helper_twice
	push %rbx
	call "seed_tls_addr"
	mov %rax,%rbx
	call "seed_tls_addr"
	mov 8(%rbx),%rcx
	add 16(%rax),%rcx
	mov %rcx,%rax
	pop %rbx
	ret
fn seed_tls_addr
	mov tls_words@gottpoff(%rip),%rax
	add %fs:0,%rax
	ret

# After a trap nothing runs.
fn blood$seed.trap
	push %rbx
	mov %fs:0,%rbx
	test %edi,%edi
	je 1f
	call __blood_trap_bounds@PLT
1:	mov 8(%rbx),%rax
	pop %rbx
	ret

# Nor after a function that never comes back, though it waits.
fn blood$seed.ends
	push %rbx
	mov %fs:0,%rbx
	test %edi,%edi
	je 1f
	call "blood$seed.last"
1:	mov 8(%rbx),%rax
	pop %rbx
	ret
fn blood$seed.last
	sub $8,%rsp
	call "blood$wait"@PLT
	ud2

# The register is saved for the caller, restored, and only then used by it.
fn blood$seed.restored
	push %rbx
	mov %rsi,%rbx
	push %r12
	sub $8,%rsp
	mov %fs:0,%r12
	mov 8(%r12),%rax
	call "blood$wait"@PLT
	add $8,%rsp
	pop %r12
	mov 8(%r12),%rax
	pop %rbx
	ret

# The wait is on a path that does not come back to the use.
fn blood$seed.other_path
	push %rbx
	mov %fs:0,%rbx
	test %edi,%edi
	je 1f
	call "blood$wait"@PLT
	pop %rbx
	ret
1:	mov 8(%rbx),%rax
	pop %rbx
	ret

# Swapped before the wait, and read again for the swap that gives it back.
fn blood$seed.swap_again
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	xor %eax,%eax
	lock cmpxchg %rbx,(%r12)
	call "blood$wait"@PLT
	mov %fs:0,%rax
	xor %ecx,%ecx
	lock cmpxchg %rcx,(%r12)
	mov %fs:0,%rbx
	xchg %rbx,(%r12)
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# Another value took the slot: a vector lane, an exchange.
fn blood$seed.slot_gone
	sub $40,%rsp
	mov %fs:0,%rax
	mov %rax,16(%rsp)
	mov %rax,24(%rsp)
	vmovsd %xmm0,16(%rsp)
	movl $0,%ecx
	xchg %rcx,24(%rsp)
	call "blood$wait"@PLT
	mov 16(%rsp),%rax
	mov 8(%rax),%rax
	mov 24(%rsp),%rcx
	mov 8(%rcx),%rax
	add $40,%rsp
	ret

# The distance of two addresses of one thread.
fn blood$seed.distance
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	mov %fs:0,%rbx
	mov %fs:0,%rax
	sub %rbx,%rax
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# Who owns a lock: the task's own number, and the thread's address only where no task runs. It may be kept.
fn blood$std.rt.lock_owner_id
	mov tls_words@gottpoff(%rip),%rax
	add %fs:0,%rax
	ret

fn blood$seed.owner_kept
	push %rbx
	call "blood$std.rt.lock_owner_id"@PLT
	mov %rax,%rbx
	call "blood$wait"@PLT
	cmp %rbx,8(%rdi)
	mov %rbx,%rdi
	call "blood$wait"@PLT
	pop %rbx
	ret

	.section .tbss,"awT",@nobits
	.align 16
	.globl tls_words
tls_words:
	.zero 512
