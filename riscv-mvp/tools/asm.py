#!/usr/bin/env python3
"""asm.py - 极简 RV32I 汇编器 (够跑 MVP demo, 无第三方依赖)

用法:
    python3 tools/asm.py sw/demo.S -o build/demo.hex

支持的指令 (与 rtl/rv32i_cpu.v 一致):
    LUI AUIPC JAL JALR
    BEQ BNE BLT BGE BLTU BGEU
    LB LH LW LBU LHU / SB SH SW
    ADDI SLTI SLTIU XORI ORI ANDI SLLI SRLI SRAI
    ADD SUB SLL SLT SLTU XOR SRL SRA OR AND

伪指令: li la mv nop j jr ret call beqz bnez
指示符: .text .data .word .byte .string/.asciz .align
表达式: 数字(0x..) / 标签 / "." 当前指令地址, 支持 +/- 与 %hi() %lo()

输出: $readmemh 可读的 32bit 小端 hex, 每行一个 word
"""
import argparse
import re
import sys

# ---------------------------------------------------------------------------
# 指令编码表
# ---------------------------------------------------------------------------
REGS = {
    'zero': 0, 'ra': 1, 'sp': 2, 'gp': 3, 'tp': 4,
    't0': 5, 't1': 6, 't2': 7,
    's0': 8, 'fp': 8, 's1': 9,
    'a0': 10, 'a1': 11, 'a2': 12, 'a3': 13, 'a4': 14, 'a5': 15,
    'a6': 16, 'a7': 17,
    's2': 18, 's3': 19, 's4': 20, 's5': 21, 's6': 22, 's7': 23,
    's8': 24, 's9': 25, 's10': 26, 's11': 27,
    't3': 28, 't4': 29, 't5': 30, 't6': 31,
}
REGS.update({'x%d' % i: i for i in range(32)})

R_TYPE = {  # mnem: (funct3, funct7)
    'add': (0b000, 0b0000000), 'sub': (0b000, 0b0100000),
    'sll': (0b001, 0b0000000), 'slt': (0b010, 0b0000000),
    'sltu': (0b011, 0b0000000), 'xor': (0b100, 0b0000000),
    'srl': (0b101, 0b0000000), 'sra': (0b101, 0b0100000),
    'or': (0b110, 0b0000000), 'and': (0b111, 0b0000000),
}
I_TYPE = {  # mnem: funct3
    'addi': 0b000, 'slti': 0b010, 'sltiu': 0b011, 'xori': 0b100,
    'ori': 0b110, 'andi': 0b111, 'slli': 0b001, 'srli': 0b101, 'srai': 0b101,
}
LOADS = {'lb': 0b000, 'lh': 0b001, 'lw': 0b010, 'lbu': 0b100, 'lhu': 0b101}
STORES = {'sb': 0b000, 'sh': 0b001, 'sw': 0b010}
BRANCHES = {'beq': 0b000, 'bne': 0b001, 'blt': 0b100,
            'bge': 0b101, 'bltu': 0b110, 'bgeu': 0b111}

OP_RTYPE, OP_ITYPE = 0b0110011, 0b0010011
OP_LOAD, OP_STORE = 0b0000011, 0b0100011
OP_BRANCH, OP_LUI, OP_AUIPC = 0b1100011, 0b0110111, 0b0010111
OP_JAL, OP_JALR = 0b1101111, 0b1100111


# ---------------------------------------------------------------------------
# 工具函数
# ---------------------------------------------------------------------------
def reg(name):
    name = name.strip()
    if name not in REGS:
        raise ValueError('未知寄存器: %r' % name)
    return REGS[name]


def try_int(text):
    """能当整数解析就返回整数, 否则返回 None (说明是符号/表达式)。"""
    text = text.strip()
    try:
        return int(text, 0)
    except ValueError:
        return None


def val_of(token, labels, addr):
    if token == '.':
        return addr
    if re.fullmatch(r'\d[\w]*', token) or re.fullmatch(r'0[xX][0-9a-fA-F]+', token):
        return int(token, 0)
    if token in labels:
        return labels[token]
    raise ValueError('未知符号: %r' % token)


def eval_plain(expr, labels, addr):
    """计算 "符号 +/- 数字 ..." 这类表达式。"""
    expr = expr.replace(' ', '')
    total, i, sign = 0, 0, 1
    while i < len(expr):
        c = expr[i]
        if c in '+-':
            sign = 1 if c == '+' else -1
            i += 1
            continue
        j = i
        while j < len(expr) and (expr[j].isalnum() or expr[j] in '_$.'):
            j += 1
        if j == i:
            raise ValueError('表达式非法: %r' % expr)
        total += sign * val_of(expr[i:j], labels, addr)
        sign = 1
        i = j
    return total


def eval_expr(text, labels, addr):
    text = text.strip()
    m = re.fullmatch(r'%(hi|lo)\s*\((.*)\)', text)
    if m:
        v = eval_expr(m.group(2), labels, addr)
        hi_val = ((v + 0x800) >> 12) << 12     # 进位修正后的高 20 位 (拼上 12 个 0)
        if m.group(1) == 'hi':
            return (hi_val >> 12) & 0xFFFFF    # 20bit 立即数, 供 lui/auipc 使用
        return v - hi_val                      # 落在 [-2048, 2047], 交给 12bit 符号扩展
    return eval_plain(text, labels, addr)


def split_mem(op):
    # "8(sp)" -> ("8", "sp"); 裸符号 -> (符号, "x0")
    m = re.fullmatch(r'(.*)\(\s*([\w.]+)\s*\)', op.strip())
    if m:
        return m.group(1).strip() or '0', m.group(2)
    return op.strip(), 'x0'


def split_ops(text):
    return [x.strip() for x in text.split(',') if x.strip()]


UNESCAPE = {'n': b'\n', 't': b'\t', 'r': b'\r', '0': b'\0',
            '\\': b'\\', '"': b'"', "'": b"'"}


def unescape(text):
    out, i = bytearray(), 0
    while i < len(text):
        if text[i] == '\\' and i + 1 < len(text):
            out += UNESCAPE.get(text[i + 1], text[i + 1].encode())
            i += 2
        else:
            out += text[i].encode()
            i += 1
    return bytes(out)


# ---------------------------------------------------------------------------
# 第一遍: 拆行 -> item 列表 (含伪指令展开)
# ---------------------------------------------------------------------------
def parse(source):
    items = []
    for raw in source.splitlines():
        line = re.sub(r'(#|//).*$', '', raw).strip()
        if not line:
            continue

        m = re.match(r'^([A-Za-z_.$][\w.$]*)\s*:\s*(.*)$', line)
        if m:
            items.append(('label', m.group(1)))
            line = m.group(2).strip()
            if not line:
                continue

        parts = line.split(None, 1)
        head = parts[0].lower()
        rest = parts[1].strip() if len(parts) > 1 else ''

        if head.startswith('.'):
            if head in ('.text', '.data', '.section', '.globl', '.global'):
                continue
            if head in ('.string', '.asciz', '.ascii'):
                s = rest
                if s.startswith('"') and s.endswith('"'):
                    s = s[1:-1]
                data = unescape(s)
                if head != '.ascii':
                    data += b'\0'
                items.append(('bytes', data))
            elif head == '.byte':
                items.append(('byte_exprs', split_ops(rest)))
            elif head == '.word':
                items.append(('word_exprs', split_ops(rest)))
            elif head == '.align':
                items.append(('align', int(rest, 0)))
            else:
                raise ValueError('不支持的指示符: %s' % head)
        else:
            items.append(('insn', head, split_ops(rest)))
    return items


def expand(items):
    """把伪指令展开成真实指令 (一条伪指令可能变成 1~2 条指令)."""
    out = []
    for it in items:
        if it[0] != 'insn':
            out.append(it)
            continue
        mnem, ops = it[1], it[2]

        if mnem == 'nop':
            out.append(('insn', 'addi', ['x0', 'x0', '0']))
        elif mnem == 'mv':
            out.append(('insn', 'addi', [ops[0], ops[1], '0']))
        elif mnem == 'li':
            rd, s = ops
            v = try_int(s)
            if v is not None and -2048 <= v <= 2047:
                out.append(('insn', 'addi', [rd, 'x0', s]))
            else:
                out.append(('insn', 'lui', [rd, '%hi(' + s + ')']))
                out.append(('insn', 'addi', [rd, rd, '%lo(' + s + ')']))
        elif mnem == 'la':
            rd, s = ops
            out.append(('insn', 'auipc', [rd, '%hi(' + s + '-.)']))
            out.append(('insn', 'addi', [rd, rd, '%lo(' + s + '-.+4)']))
        elif mnem == 'j':
            out.append(('insn', 'jal', ['x0', ops[0]]))
        elif mnem == 'jr':
            out.append(('insn', 'jalr', ['x0', ops[0], '0']))
        elif mnem == 'ret':
            out.append(('insn', 'jalr', ['x0', 'ra', '0']))
        elif mnem == 'call':
            out.append(('insn', 'jal', ['ra', ops[0]]))
        elif mnem in ('beqz', 'bnez'):
            out.append(('insn', 'beq' if mnem == 'beqz' else 'bne',
                        [ops[0], 'x0', ops[1]]))
        else:
            out.append(it)
    return out


def item_size(it):
    if it[0] == 'insn':
        return 4
    if it[0] == 'word_exprs':
        return 4 * len(it[1])
    if it[0] == 'bytes':
        return len(it[1])
    if it[0] == 'byte_exprs':
        return len(it[1])
    return 0        # label



# ---------------------------------------------------------------------------
# 指令编码
# ---------------------------------------------------------------------------
def enc_r(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_i(imm, rs1, f3, rd, op):
    return (((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12)
            | (rd << 7) | op)


def enc_s(imm, rs2, rs1, f3, op):
    imm &= 0xFFF
    return (((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12)
            | ((imm & 0x1F) << 7) | op)


def enc_b(imm, rs2, rs1, f3, op):
    imm &= 0x1FFF
    return (((imm >> 12) & 1) << 31 | ((imm >> 5) & 0x3F) << 25
            | rs2 << 20 | rs1 << 15 | f3 << 12
            | ((imm >> 1) & 0xF) << 8 | ((imm >> 11) & 1) << 7 | op)


def enc_u(imm, rd, op):
    return (imm & 0xFFFFF000) | (rd << 7) | op


def enc_j(imm, rd, op):
    imm &= 0x1FFFFF
    return (((imm >> 20) & 1) << 31 | ((imm >> 1) & 0x3FF) << 21
            | ((imm >> 11) & 1) << 20 | ((imm >> 12) & 0xFF) << 12
            | rd << 7 | op)


def encode(mnem, ops, addr, labels):
    if mnem in R_TYPE:
        f3, f7 = R_TYPE[mnem]
        rd, rs1, rs2 = (reg(o) for o in ops)
        return enc_r(f7, rs2, rs1, f3, rd, OP_RTYPE)

    if mnem in I_TYPE:
        rd, rs1 = reg(ops[0]), reg(ops[1])
        v = eval_expr(ops[2], labels, addr)
        f3 = I_TYPE[mnem]
        if mnem in ('slli', 'srli', 'srai'):
            f7 = 0b0100000 if mnem == 'srai' else 0
            return enc_r(f7, v & 0x1F, rs1, f3, rd, OP_ITYPE)
        return enc_i(v, rs1, f3, rd, OP_ITYPE)

    if mnem in LOADS:
        rd = reg(ops[0])
        off, base = split_mem(ops[1])
        v = eval_expr(off, labels, addr)
        return enc_i(v, reg(base), LOADS[mnem], rd, OP_LOAD)

    if mnem in STORES:
        rs2 = reg(ops[0])
        off, base = split_mem(ops[1])
        v = eval_expr(off, labels, addr)
        return enc_s(v, rs2, reg(base), STORES[mnem], OP_STORE)

    if mnem in BRANCHES:
        rs1, rs2 = reg(ops[0]), reg(ops[1])
        off = eval_expr(ops[2], labels, addr) - addr
        return enc_b(off, rs2, rs1, BRANCHES[mnem], OP_BRANCH)

    if mnem == 'jal':
        off = eval_expr(ops[1], labels, addr) - addr
        return enc_j(off, reg(ops[0]), OP_JAL)

    if mnem == 'jalr':
        rd = reg(ops[0])
        v = eval_expr(ops[2], labels, addr) if len(ops) > 2 else 0
        return enc_i(v, reg(ops[1]), 0b000, rd, OP_JALR)

    if mnem == 'lui':
        v = eval_expr(ops[1], labels, addr) & 0xFFFFF      # lui 的操作数是 20bit 立即数
        return enc_u(v << 12, reg(ops[0]), OP_LUI)

    if mnem == 'auipc':
        v = eval_expr(ops[1], labels, addr) & 0xFFFFF      # auipc 同理
        return enc_u(v << 12, reg(ops[0]), OP_AUIPC)

    raise ValueError('不支持的指令: %s' % mnem)


# ---------------------------------------------------------------------------
# 第二遍: 计算标签地址 + 生成机器码
# ---------------------------------------------------------------------------
def assemble(source):
    items = expand(parse(source))

    labels, addr = {}, 0
    for it in items:
        if it[0] == 'label':
            labels[it[1]] = addr
        elif it[0] == 'align':
            n = 1 << it[1]
            addr = (addr + n - 1) & ~(n - 1)
        else:
            addr += item_size(it)

    out, addr = bytearray(), 0
    for it in items:
        if it[0] == 'label':
            continue
        if it[0] == 'align':
            n = 1 << it[1]
            while addr % n:
                out.append(0)
                addr += 1
        elif it[0] == 'insn':
            w = encode(it[1], it[2], addr, labels)
            out += w.to_bytes(4, 'little')
            addr += 4
        elif it[0] == 'bytes':
            out += it[1]
            addr += len(it[1])
        elif it[0] == 'byte_exprs':
            for e in it[1]:
                out.append(eval_expr(e, labels, addr) & 0xFF)
                addr += 1
        elif it[0] == 'word_exprs':
            for e in it[1]:
                w = eval_expr(e, labels, addr) & 0xFFFFFFFF
                out += w.to_bytes(4, 'little')
                addr += 4

    while len(out) % 4:                 # 补齐到整字
        out.append(0)

    return out


def to_hex(data):
    return '\n'.join('%08x' % int.from_bytes(data[i:i + 4], 'little')
                     for i in range(0, len(data), 4)) + '\n'


def main():
    ap = argparse.ArgumentParser(description='极简 RV32I 汇编器')
    ap.add_argument('src', help='汇编源文件 (.S)')
    ap.add_argument('-o', '--out', help='输出 hex 文件 (默认 stdout)')
    args = ap.parse_args()

    with open(args.src, 'r', encoding='utf-8') as f:
        text = f.read()

    try:
        data = assemble(text)
    except ValueError as e:
        sys.exit('%s: %s' % (args.src, e))

    hex_text = to_hex(data)
    if args.out:
        with open(args.out, 'w', encoding='utf-8') as f:
            f.write(hex_text)
        print('%s: %d 字节 -> %s' % (args.src, len(data), args.out))
    else:
        sys.stdout.write(hex_text)


if __name__ == '__main__':
    main()

