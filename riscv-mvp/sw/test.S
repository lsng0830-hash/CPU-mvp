#=============================================================================
# test.S - 指令覆盖自测
#   每条指令算出一个值, 和期望值比较; 不相等就让 t5 (失败计数) 加 1
#   最后打印 "fail=0x........", 并以 t5 作为退出码 (0 = 全部通过)
#=============================================================================
        .text
_start:
        li   s0, 0x10000000         # MMIO 基址
        li   t5, 0                  # t5 = 失败计数
        li   s1, 0                  # s1 = 测试序号

        #---------------- 立即数类算术/逻辑 ----------------
        li   a0, 100
        addi a0, a0, -1             # 99
        li   a1, 99
        call check

        li   a0, 3
        slli a0, a0, 4              # 48
        li   a1, 48
        call check

        li   a0, 0x80
        srli a0, a0, 3              # 0x10
        li   a1, 0x10
        call check

        li   a0, -16
        srai a0, a0, 2              # -4
        li   a1, -4
        call check

        li   a0, 5
        slti a0, a0, 7              # 1
        li   a1, 1
        call check

        li   a0, -5
        slti a0, a0, 0              # 1 (有符号)
        li   a1, 1
        call check

        li   a0, -5
        sltiu a0, a0, 0             # 0 (无符号: 0xFFFFFFFB < 0 为假)
        li   a1, 0
        call check

        li   a0, 0x0F0F
        xori a0, a0, 0x00FF         # 0x0FF0
        li   a1, 0x0FF0
        call check

        li   a0, 0x10
        ori  a0, a0, 0x01           # 0x11
        li   a1, 0x11
        call check

        li   a0, 0xFF
        andi a0, a0, 0x0F           # 0x0F
        li   a1, 0x0F
        call check

        #---------------- 寄存器类算术/逻辑 ----------------
        li   a0, 0x7FFFFFFF
        li   a2, 1
        add  a0, a0, a2             # 0x80000000 (溢出回绕)
        li   a1, 0x80000000
        call check

        li   a0, 5
        li   a2, 8
        sub  a0, a0, a2             # -3
        li   a1, -3
        call check

        li   a0, 1
        li   a2, 8
        sll  a0, a0, a2             # 0x100
        li   a1, 0x100
        call check

        li   a0, 0x80000000
        li   a2, 4
        srl  a0, a0, a2             # 0x08000000 (逻辑右移)
        li   a1, 0x08000000
        call check

        li   a0, 0x80000000
        li   a2, 4
        sra  a0, a0, a2             # 0xF8000000 (算术右移)
        li   a1, 0xF8000000
        call check

        li   a0, -1
        li   a2, 1
        slt  a0, a0, a2             # 1 (有符号)
        li   a1, 1
        call check

        li   a0, -1
        li   a2, 1
        sltu a0, a0, a2             # 0 (无符号)
        li   a1, 0
        call check

        li   a0, 0xAA
        li   a2, 0x55
        xor  a0, a0, a2             # 0xFF
        li   a1, 0xFF
        call check

        li   a0, 0xAA
        li   a2, 0x55
        or   a0, a0, a2             # 0xFF
        li   a1, 0xFF
        call check

        li   a0, 0xAA
        li   a2, 0x55
        and  a0, a0, a2             # 0
        li   a1, 0
        call check

        #---------------- LUI / 大立即数 (lui + addi 负数补偿) ----------------
        lui  a0, 0x12345            # 0x12345000
        li   a1, 0x12345000
        call check

        li   a0, 0xDEADBEEF
        li   a1, 0xDEADBEEF
        call check

        #---------------- 分支 ----------------
        li   t6, 0
        li   t0, 1
        li   t1, 2
        blt  t0, t1, br1
        addi t6, t6, 1
br1:    bge  t1, t0, br2
        addi t6, t6, 1
br2:    bltu t0, t1, br3
        addi t6, t6, 1
br3:    bgeu t1, t0, br4
        addi t6, t6, 1
br4:    bne  t0, t1, br5
        addi t6, t6, 1
br5:    beq  t0, t0, br6
        addi t6, t6, 1
br6:    mv   a0, t6
        li   a1, 0
        call check

        #---------------- 访存: sw/lw/sb/sh/lb/lbu/lh/lhu ----------------
        la   t4, buf
        li   t0, 0x8899AABB
        sw   t0, 0(t4)
        lw   a0, 0(t4)
        li   a1, 0x8899AABB
        call check

        lbu  a0, 0(t4)              # 0xBB
        li   a1, 0xBB
        call check

        lb   a0, 0(t4)              # 符号扩展 -> -69
        li   a1, -69
        call check

        lbu  a0, 1(t4)              # 0xAA
        li   a1, 0xAA
        call check

        lhu  a0, 0(t4)              # 0xAABB
        li   a1, 0xAABB
        call check

        lh   a0, 0(t4)              # 符号扩展 -> -21829
        li   a1, -21829
        call check

        li   t0, 0x55
        sb   t0, 1(t4)
        lw   a0, 0(t4)              # 0x889955BB
        li   a1, 0x889955BB
        call check

        li   t0, 0x1234
        sh   t0, 2(t4)
        lhu  a0, 2(t4)              # 0x1234
        li   a1, 0x1234
        call check

        lw   a0, 0(t4)              # 0x123455BB
        li   a1, 0x123455BB
        call check

        #---------------- 打印结果并退出 ----------------
        la   a1, msg_prefix
        call puts
        mv   a0, t5
        call print_hex
        la   a1, msg_nl
        call puts

        sw   t5, 4(s0)              # 退出码 = 失败数
done:   j    done

#-----------------------------------------------------------------------------
# 子程序 (同时覆盖 jal / jalr / ret)
#-----------------------------------------------------------------------------
# check: a0 == a1 ? 不相等则 t5++, 并打印 "T<idx> got=<a0> exp=<a1>"
check:
        addi s1, s1, 1
        beq  a0, a1, check_ret
        addi t5, t5, 1
        mv   s2, a0
        mv   s3, a1
        la   a1, msg_t
        call puts
        mv   a0, s1
        call print_hex
        la   a1, msg_got
        call puts
        mv   a0, s2
        call print_hex
        la   a1, msg_exp
        call puts
        mv   a0, s3
        call print_hex
        la   a1, msg_nl
        call puts
check_ret:
        ret

# puts: 从 a1 指向的 C 字符串打印到 MMIO
puts:
        li   t1, 0x10000000
puts_loop:
        lbu  t2, 0(a1)
        beqz t2, puts_ret
        sb   t2, 0(t1)
        addi a1, a1, 1
        j    puts_loop
puts_ret:
        ret

# print_hex: 以 8 位十六进制打印 a0
print_hex:
        li   t0, 8
        li   t1, 0x10000000
ph_loop:
        srli t2, a0, 28
        li   t3, 10
        blt  t2, t3, ph_digit
        addi t2, t2, 87             # 'a' - 10
        j    ph_out
ph_digit:
        addi t2, t2, 48             # '0'
ph_out:
        sb   t2, 0(t1)
        slli a0, a0, 4
        addi t0, t0, -1
        bnez t0, ph_loop
        ret

        .align 2
buf:        .word 0
msg_t:      .string "T"
msg_got:    .string " got=0x"
msg_exp:    .string " exp=0x"
msg_prefix: .string "fail=0x"
msg_nl:     .string "\n"
