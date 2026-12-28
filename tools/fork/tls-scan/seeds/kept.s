# Functions that use a thread address after a call in which the task may have moved. The scan must name each one.
# A line `# finds <function>` says so; test.sh compares the two lists. `blood$wait` is defined nowhere: nobody knows
# what it does, so it may wait.
	.text
	.macro fn name
	.globl "\name"
	.type "\name", @function
"\name":
	.endm

# The question std asks for the running task: an address is stale after a wait only where a task runs.
fn blood$std.rt.det_sched_slot
	mov slot@GOTPCREL(%rip),%rax
	mov (%rax),%rax
	ret

# finds seed.owner_in_a_task
fn blood$seed.owner_in_a_task
	push %rbx
	push %r12
	push %r13
	mov %rdi,%r13
	mov %fs:0,%rbx
	call "blood$std.rt.det_sched_slot"
	test %rax,%rax
	je 1f
	cmpq $0,0x20(%rax)
	jne 1f
	mov %rbx,%r12
	jmp 2f
1:	xor %r12d,%r12d
2:	call "blood$wait"@PLT
	cmp %r12,8(%r13)
	pop %r13
	pop %r12
	pop %rbx
	ret

# finds seed.slot_of_before
fn blood$seed.slot_of_before
	push %rbx
	push %r12
	call "blood$std.rt.det_sched_slot"
	mov %rax,%r12
	call "blood$wait"@PLT
	mov %fs:0,%rbx
	test %r12,%r12
	jne 1f
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
1:	pop %r12
	pop %rbx
	ret

fn blood$seed.sized
	ret
	.size "blood$seed.sized", 1
	nopw 0(%rax,%rax)
# finds code before seed.register
	push %rbx
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
	pop %rbx
	ret

# finds seed.register
fn blood$seed.register
	push %rbx
	mov %fs:0,%rbx
	add tls_words@gottpoff(%rip),%rbx
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
	pop %rbx
	ret

# finds seed.stack_slot
fn blood$seed.stack_slot
	push %rbp
	mov %rsp,%rbp
	sub $32,%rsp
	mov tls_words@gottpoff(%rip),%rcx
	mov %fs:0,%rax
	lea (%rax,%rcx),%rax
	mov %rax,-16(%rbp)
	call "blood$wait"@PLT
	mov -16(%rbp),%rcx
	movq $0,(%rcx)
	leave
	ret

# The slot is written through rsp and read through rbp.
# finds seed.slot_two_names
fn blood$seed.slot_two_names
	push %rbp
	mov %rsp,%rbp
	sub $32,%rsp
	mov %fs:0,%rax
	mov %rax,(%rsp)
	call "blood$wait"@PLT
	mov -32(%rbp),%rcx
	mov (%rcx),%rax
	add $32,%rsp
	pop %rbp
	ret

# Two pointers stored at once.
# finds seed.vector_spill
fn blood$seed.vector_spill
	sub $24,%rsp
	mov %fs:0,%rax
	vmovq %rax,%xmm0
	vpunpcklqdq %xmm0,%xmm0,%xmm0
	vmovdqu %xmm0,(%rsp)
	call "blood$wait"@PLT
	mov 8(%rsp),%rax
	mov (%rax),%rax
	add $24,%rsp
	ret

# Kept on one of two paths only.
# finds seed.one_path
fn blood$seed.one_path
	push %rbx
	mov %fs:0,%rbx
	test %edi,%edi
	je 1f
	call "blood$wait"@PLT
1:	mov 8(%rbx),%rax
	pop %rbx
	ret

# The use stands before the call, and a loop comes back to it.
# finds seed.loop
fn blood$seed.loop
	push %rbx
	push %r12
	mov %edi,%r12d
	mov %fs:0,%rbx
1:	mov 8(%rbx),%rax
	call "blood$wait"@PLT
	dec %r12d
	jne 1b
	pop %r12
	pop %rbx
	ret

# The wait is three calls down, behind a pointer.
# finds seed.deep
fn blood$seed.deep
	push %rbx
	mov %fs:0,%rbx
	call "blood$seed.upper"
	mov 8(%rbx),%rax
	pop %rbx
	ret
fn blood$seed.upper
	sub $8,%rsp
	call "blood$seed.middle"
	add $8,%rsp
	ret
fn blood$seed.middle
	sub $8,%rsp
	call *(%rdi)
	add $8,%rsp
	ret

# The address comes as an argument, and is kept by the function that got it.
# finds seed.callee
fn blood$seed.gives_argument
	mov %fs:0,%rdi
	jmp "blood$seed.callee"
fn blood$seed.callee
	push %r14
	mov %rdi,%r14
	call "blood$wait"@PLT
	mov 8(%r14),%rax
	pop %r14
	ret

# The address comes from a helper, as it does under the reload rule.
# finds seed.from_helper
fn blood$seed.from_helper
	push %rbx
	call "seed_tls_addr"
	mov %rax,%rbx
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
	pop %rbx
	ret
fn seed_tls_addr
	mov tls_words@gottpoff(%rip),%rax
	add %fs:0,%rax
	ret

# The address of a shared library's thread-locals.
# finds seed.shared_library
fn blood$seed.shared_library
	push %rbx
	lea tls_words@tlsld(%rip),%rdi
	call __tls_get_addr@PLT
	mov %rax,%rbx
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
	pop %rbx
	ret

# The kept address is not read but given away: stored, compared, passed on, returned.
# finds seed.stored
fn blood$seed.stored
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	mov %rbx,8(%r12)
	add $8,%rsp
	pop %r12
	pop %rbx
	ret
# finds seed.compared
fn blood$seed.compared
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	cmp %rbx,%r12
	sete %al
	add $8,%rsp
	pop %r12
	pop %rbx
	ret
# finds seed.passed_on
fn blood$seed.passed_on
	push %rbx
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	mov %rbx,%rdi
	call free@PLT
	pop %rbx
	ret
# finds seed.returned
fn blood$seed.returned
	push %rbx
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	lea 16(%rbx),%rax
	pop %rbx
	ret

# The use stands in a case of a jump table.
# finds seed.jump_table
fn blood$seed.jump_table
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	lea 9f(%rip),%rax
	movslq (%rax,%r12,4),%rcx
	add %rax,%rcx
	jmp *%rcx
7:	xor %eax,%eax
	jmp 6f
8:	mov 8(%rbx),%rax
6:	add $8,%rsp
	pop %r12
	pop %rbx
	ret
	.section .rodata,"a"
9:	.long 7b-9b
	.long 8b-9b
	.text

# The same, where a plain jump from before the wait leads to that case too.
# finds seed.jump_table_shared
fn blood$seed.jump_table_shared
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	test %rdi,%rdi
	je 8f
	call "blood$wait"@PLT
	lea 9f(%rip),%rax
	movslq (%rax,%r12,4),%rcx
	add %rax,%rcx
	jmp *%rcx
7:	xor %eax,%eax
	jmp 6f
8:	mov 8(%rbx),%rax
6:	add $8,%rsp
	pop %r12
	pop %rbx
	ret
	.section .rodata,"a"
9:	.long 7b-9b
	.long 8b-9b

# The two instructions of the reload rule, in its order: the offset, then the thread pointer. The rule reads again at
# each read in the source; an address that one read made and a slow path keeps is still wrong.
# finds seed.fresh_slow_path
	.text
fn blood$seed.fresh_slow_path
	push %rbx
	mov tls_words@gottpoff(%rip),%rbx
	add %fs:0,%rbx
	cmpq $0,(%rbx)
	je 2f
1:	mov 8(%rbx),%rax
	pop %rbx
	ret
2:	call "blood$wait"@PLT
	jmp 1b

# A lock takes and gives back an owner word that holds the address: the new value, then the expected one. An
# exchange with memory is also how a sequentially consistent store is compiled.
# finds seed.swap_new
fn blood$seed.swap_new
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	xor %eax,%eax
	lock cmpxchg %rbx,(%r12)
	sete %al
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# finds seed.swap_expected
fn blood$seed.swap_expected
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	mov %rbx,%rax
	xor %ecx,%ecx
	lock cmpxchg %rcx,(%r12)
	sete %al
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# finds seed.swap_16_bytes
fn blood$seed.swap_16_bytes
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	xor %eax,%eax
	xor %edx,%edx
	xor %ecx,%ecx
	lock cmpxchg16b (%r12)
	sete %al
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# finds seed.exchanged
fn blood$seed.exchanged
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	xchg %rbx,(%r12)
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# finds seed.fetch_add
fn blood$seed.fetch_add
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	lock xadd %rbx,(%r12)
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# finds seed.xor_memory
fn blood$seed.xor_memory
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	lock xor %rbx,(%r12)
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# How a compiler asks whether a pointer is inside the block.
# finds seed.subtracted
fn blood$seed.subtracted
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	call "blood$wait"@PLT
	sub %rbx,%r12
	cmp $512,%r12
	setb %al
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

# The swap puts the address into a stack slot.
# finds seed.swap_into_slot
fn blood$seed.swap_into_slot
	sub $24,%rsp
	mov %fs:0,%rcx
	movq $0,8(%rsp)
	xor %eax,%eax
	lock cmpxchg %rcx,8(%rsp)
	call "blood$wait"@PLT
	mov 8(%rsp),%rcx
	mov 8(%rcx),%rax
	add $24,%rsp
	ret

# A store beside the slot that is narrower than its register: 8 bytes of a vector below it, 4 bytes at its far end.
# finds seed.lane_beside
fn blood$seed.lane_beside
	sub $40,%rsp
	mov %fs:0,%rax
	mov %rax,16(%rsp)
	vmovsd %xmm0,8(%rsp)
	movhps %xmm1,8(%rsp)
	call "blood$wait"@PLT
	mov 16(%rsp),%rax
	mov 8(%rax),%rax
	add $40,%rsp
	ret

# finds seed.half_lane_beside
fn blood$seed.half_lane_beside
	sub $40,%rsp
	mov %fs:0,%rax
	mov %rax,16(%rsp)
	vmovss %xmm0,12(%rsp)
	vmovd %xmm0,8(%rsp)
	call "blood$wait"@PLT
	mov 16(%rsp),%rax
	mov 8(%rax),%rax
	add $40,%rsp
	ret

# Two addresses, made apart and kept across one call: an allowance of 1 does not cover the second.
# finds seed.two
fn blood$seed.two
	push %rbx
	push %r12
	sub $8,%rsp
	mov %rdi,%r12
	mov %fs:0,%rbx
	add tls_words@gottpoff(%rip),%rbx
	mov %fs:0,%r12
	call "blood$wait"@PLT
	mov 8(%rbx),%rax
	add 16(%r12),%rax
	add $8,%rsp
	pop %r12
	pop %rbx
	ret

	.section .tbss,"awT",@nobits
	.align 16
	.globl tls_words
tls_words:
	.zero 512

# The same behind a tail call. Before linking such a jump seems to go to the next instruction, here the padding.
# finds seed.jump_table_tail
	.text
fn blood$seed.jump_table_tail
	sub $24,%rsp
	mov %fs:0,%rax
	lea 9f(%rip),%rcx
	movslq (%rcx,%rdi,4),%rdx
	add %rcx,%rdx
	jmp *%rdx
7:	add $24,%rsp
	jmp "blood$wait"@PLT
	xchg %ax,%ax
8:	mov %rax,8(%rsp)
	call "blood$wait"@PLT
	mov 8(%rsp),%rax
	mov 8(%rax),%rax
	add $24,%rsp
	ret
	.section .rodata,"a"
9:	.long 7b-9b
	.long 8b-9b
