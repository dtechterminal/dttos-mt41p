@ For tests/fibre-vm.sh: gives QEMU's PCI devices their addresses, then starts
@ the kernel. The memory of 00:01.0 becomes the chip's registers at 0x1f000000,
@ 00:02.0 the serial port at 0x3eff1000.
	.arm
	ldr r1, =0x3f008000
	ldr r0, =0x10000000
	str r0, [r1, #0x10]
	ldr r0, =0x1f000000
	str r0, [r1, #0x18]
	mov r0, #0
	str r0, [r1, #0x1c]
	mov r0, #2
	str r0, [r1, #4]
	ldr r1, =0x3f010000
	ldr r0, =0x1001
	str r0, [r1, #0x10]
	mov r0, #1
	str r0, [r1, #4]
	mov r0, #0
	mvn r1, #0
	ldr r2, =0x50100000
	ldr pc, =0x40208000
	.ltorg
