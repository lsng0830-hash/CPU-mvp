#=============================================================================
# demo.S - MVP 测试程序
#   1) 通过 MMIO(0x1000_0000) 打印字符串 "Hello, RISC-V!"
#   2) 做一次算术自检: sum(1..10) 必须等于 55
#   3) 通过 MMIO(0x1000_0004) 退出, 退出码 0 = 成功
#=============================================================================
        .text
_start:
        li   s0, 0x10000000         # s0 = MMIO 基址: +0 打印字符, +4 退出

        #---------------- 1) Hello World ----------------
        la   a1, msg1               # a1 = 字符串地址 (auipc + addi)
print1:
        lbu  a0, 0(a1)              # 取一个字符
        beqz a0, arith              # 遇到 '\0' -> 进入算术自检
        sb   a0, 0(s0)              # 写到 MMIO -> 终端打印
        addi a1, a1, 1
        j    print1

        #---------------- 2) 算术自检 ----------------
arith:
        li   t0, 0                  # t0 = i
        li   t1, 0                  # t1 = sum
        li   t2, 10
loop:
        addi t0, t0, 1
        add  t1, t1, t0
        blt  t0, t2, loop
        li   t3, 55                 # 期望值
        sub  t4, t1, t3             # t4 == 0 -> 通过

        bnez t4, fail
        la   a1, msg_ok
        j    print2
fail:
        la   a1, msg_bad
print2:
        lbu  a0, 0(a1)
        beqz a0, done
        sb   a0, 0(s0)
        addi a1, a1, 1
        j    print2

        #---------------- 3) 退出 ----------------
done:
        sw   t4, 4(s0)              # 写 MMIO+4 -> 退出, 退出码 = t4
        j    done                   # 不会执行到

        .align 2
msg1:    .string "Hello, RISC-V!\n"
msg_ok:  .string "sum(1..10) = 55  OK\n"
msg_bad: .string "sum(1..10) != 55  FAILED\n"
