# RISC-V CPU MVP（单周期 RV32I 子集）

一个用 Verilog 写的**最小可跑 RISC-V CPU**：单周期、哈佛结构、RV32I 基础整数指令子集，
配一个自写的极简汇编器和一个逐拍打印的 testbench，**不依赖任何 RISC-V 交叉工具链**，
在 macOS 上只要 `iverilog + python3` 就能一次跑通。

实际运行结果：

```
$ make
[load] 46 个 word
Hello, RISC-V!
sum(1..10) = 55  OK

[exit] code=0, cycles=222

$ make test
[load] 236 个 word
fail=0x00000000

[exit] code=0, cycles=388
```

`make run` 是 Hello World + 一次算术自检；`make test` 是 32 项指令级自测，`fail=0x00000000` 表示全过。

---

## 1. 环境要求

| 依赖 | 作用 | 你机器上的状态 |
|---|---|---|
| `iverilog` / `vvp` | 仿真（必需） | ✅ 已装 `/opt/homebrew/bin/iverilog` (v13.0) |
| `python3` | 跑自写汇编器（必需） | ✅ 系统自带 |
| `gtkwave` | 看波形（可选） | ❌ 未装，用 `make trace` 代替 |
| `verilator` | 更快的仿真/lint（可选） | ❌ 未装 |
| `yosys` | 综合（可选） | ❌ 未装 |
| `riscv32-unknown-elf-gcc` / `riscv64-elf-gcc` | 编译 C/标准汇编（**本项目不需要**） | ❌ 未装，且 Apple clang 也没有 RISC-V 后端 |

所以：**开箱即跑，不用装任何东西**。想跑 C 代码再补工具链：

```bash
brew install riscv64-elf-gcc          # 想编译 C 时需要
brew install --cask gtkwave           # 想看波形时（还需要 tb 里加 $dumpfile/$dumpvars）
```

---

## 2. 目录结构

```
riscv-mvp/
├── rtl/
│   ├── rv32i_cpu.v      # CPU 本体（约 210 行，单周期）
│   └── mem.v            # 64KB 双端口 RAM + MMIO（打印/退出）
├── sim/
│   ├── tb_cpu.v         # 主 testbench：装程序、字符输出、超时保护、退出码
│   └── trace_tb.v       # 调试 testbench：逐拍打印 PC/指令/访存
├── tools/
│   └── asm.py           # 极简 RV32I 汇编器（两遍扫描 + 伪指令展开）
├── sw/
│   ├── demo.S           # Hello World + sum(1..10)==55 自检
│   └── test.S           # 32 项指令覆盖自测
├── build/               # 过程产物：hex、仿真可执行、运行日志（可 make clean 重建）
├── Makefile
└── README.md
```

---

## 3. 快速开始

```bash
make                      # = make run：汇编 demo.S + 仿真，打印 Hello
make test                 # 跑 32 项指令自测
make trace TRACE_MAX=20   # 逐拍打印 PC/指令/访存，前 20 拍
make hex PROG=sw/test.S   # 只汇编出 hex
make clean                # 删掉 build/
```

`build/` 里的过程文件：

| 文件 | 内容 |
|---|---|
| `build/demo.hex` / `build/test.hex` | 汇编器输出的机器码（每行一个 32bit word） |
| `build/sim` | iverilog 编出的仿真可执行 |
| `build/trace` | 逐拍调试用仿真可执行 |
| `build/*.log` | `make run` / `make test` / `make trace` 的真实输出 |

---

## 4. 代码简介

### 4.1 `rtl/rv32i_cpu.v` —— CPU 本体

单周期：取指 → 译码 → 执行 → 访存 → 写回**全部在一拍内完成**，时钟上升沿只做两件事：
更新 PC、写寄存器堆。

内部结构非常直白：

1. **译码**（纯 `wire`）：把 `inst` 拆成 `opcode/rd/funct3/rs1/rs2/funct7`，
   用移位拼接生成 I/S/B/U/J 五种立即数，用组合逻辑读出 `rs1_v/rs2_v`。
2. **一个 `always @*` 大 `case(opcode)`**：算出 `wb`（写回值）、`rf_we`、`daddr`、
   `dwdata`、`dwstrb`、`dwe`、`pc_next`。开头先给所有输出赋默认值（不写存储器、不写寄存器、
   PC+4），所以不需要在几十个分支里逐个兜底。
3. **一个 `always @(posedge clk or negedge rst_n)`**：复位清 PC 和 32 个寄存器；
   正常时 `pc <= pc_next`、`if (rf_we && rd != 0) regs[rd] <= wb`；`halt=1` 时整体冻结。

几个实现细节：

- `x0` 恒为 0：读的时候 `(rs1==0) ? 0 : regs[rs1]`，写的时候 `rd != 0` 才写。
- 取数对齐：`lane = drdata >> {daddr[1:0], 3'b000}`，`lb/lbu/lh/lhu` 都从 `lane` 取低位，
  `lb/lh` 再用 `{{24{lane[7]}}, ...}` 做符号扩展。
- 存数字节使能：`sb` 用 `4'b0001 << daddr[1:0]`，`sh` 用 `daddr[1] ? 4'b1100 : 4'b0011`，
  写数据用 `{4{rs2_v[7:0]}}` 复制到 4 个 lane，由 `dwstrb` 选。
- 未实现的 opcode 落到 `default:`，什么都不做，等于 NOP，不会跑飞成未知状态。
- `jalr` 目标 `(rs1_v + imm_i) & ~1`（清最低位）。

### 4.2 `rtl/mem.v` —— 存储器 + MMIO

- 指令端口和数据端口分开（哈佛结构），读都是组合逻辑，写只在时钟上升沿发生。
- RAM：`0x0000_0000` 起 64KB，按字节使能整字回写：
  `ram[a] <= (ram[a] & ~mask) | (dwdata & mask)`，`mask` 由 `dwstrb` 复制成 32 位。
- 指令地址越界返回 `0x0000_0013`（`addi x0,x0,0`，即 NOP），数据越界返回 0。
- MMIO：
  - 写 `0x1000_0000` → `tx_valid` 打一拍，testbench 打出字符（模拟 UART TX）。
  - 写 `0x1000_0004` → `exited=1`，`exit_code=dwdata`，testbench 结束仿真。

### 4.3 `sim/tb_cpu.v` / `sim/trace_tb.v`

- `tb_cpu.v`：用 `$value$plusargs("hex=%s")` 取程序路径，用 `$fopen/$fscanf` 手工把 hex 读进
  `u_mem.ram`，复位 3 拍后放开，`wait(exited)` 结束；带 20 万拍超时保护，打印退出码和总周期数。
- `trace_tb.v`：每拍打印 `pc / inst / dwe / daddr / dwdata / dwstrb / drdata / x10 / x11`，
  `+max=N` 限制拍数。定位 bug 基本全靠它。

### 4.4 `tools/asm.py` —— 极简汇编器

为什么自己写：你机器上没有 RISC-V 交叉编译器，而 MVP 只需要几十条指令，
写一个 400 行的 Python 汇编器比装 300MB 工具链划算。

流程：**拆行 → 伪指令展开 → 第一遍算标签地址 → 第二遍编码**。

- 支持 RV32I 基础整数指令 + 伪指令 `li / la / mv / nop / j / jr / ret / call / beqz / bnez`。
- 支持 `.text .data .word .byte .string/.asciz .align`。
- 操作数可以用 `label+4` 这类表达式，`.` 表示当前指令地址。
- `%hi(x)` / `%lo(x)` 自带**进位补偿**：`hi = ((x + 0x800) >> 12)`，`lo = x - hi*4096`，
  所以 `li a0, 0xDEADBEEF`、`li a1, 0x889955BB` 这种数也能正确装进寄存器。
- `la rd, sym` 展开成 `auipc rd, %hi(sym-.)` + `addi rd, rd, %lo(sym-.+4)`，即 PC 相对寻址。
- 输出是 `$fscanf` 能读的 hex，每行一个 32bit 小端字。

### 4.5 `sw/demo.S` 和 `sw/test.S`

- `demo.S`：用 `lbu` 循环把字符串逐字节 `sb` 到 MMIO 打印；再算 `sum(1..10)`，与 55 比较，
  把差值作为退出码（0 = 通过）。
- `test.S`：32 项自测（含 `srai` 负数、`sltu` 无符号、`lb` 符号扩展、`sh/sb` 字节使能、
  6 种分支跳/不跳、`lui` 与 `li` 大立即数）。通过子程序 `check`（用 `jal/jalr/ret` 调用）比较，
  失败就打印 `T<序号> got=0x... exp=0x...` 并让 `t5` 加一，
  最后打印 `fail=0x........` 并以它作为退出码。

---

## 5. MMIO 约定

| 地址 | 读 | 写 |
|---|---|---|
| `0x0000_0000` ~ `0x0000_FFFF` | 存储器内容 | 存储器内容（支持 sb/sh/sw） |
| `0x1000_0000` | 0 | 打印 `dwdata[7:0]` 一个字符 |
| `0x1000_0004` | 0 | 退出，`exit_code = dwdata` |

---

## 6. 支持的指令

| 类别 | 指令 |
|---|---|
| U 型 | `lui` `auipc` |
| 跳转 | `jal` `jalr` |
| 分支 | `beq` `bne` `blt` `bge` `bltu` `bgeu` |
| 取数 | `lb` `lh` `lw` `lbu` `lhu` |
| 存数 | `sb` `sh` `sw` |
| 立即数运算 | `addi` `slti` `sltiu` `xori` `ori` `andi` `slli` `srli` `srai` |
| 寄存器运算 | `add` `sub` `sll` `slt` `sltu` `xor` `srl` `sra` `or` `and` |
| 伪指令 | `li` `la` `mv` `nop` `j` `jr` `ret` `call` `beqz` `bnez` |


---

## 7. 过程中遇到的问题（踩坑记录）

### ① 没有 RISC-V 工具链
`which riscv*-gcc` 全空，`clang --print-targets` 也只有 aarch64/arm/x86，没有 riscv 后端。
→ 不自建工具链，改**自写 `tools/asm.py`**，直接从 `.S` 生成 hex。代价是只支持我用到的语法子集。

### ② Python 字符串格式化把 `%hi(` 当成格式符
`'%hi(%s)' % s` 直接抛 `TypeError: %i format: a number is required`。
→ 改成字符串拼接 `'%hi(' + s + ')'`。

### ③ `exited` 未初始化 → PC 永远不动（最隐蔽的一个）
现象：编译通过，但仿真一直 `[timeout] PC=00000000`，PC 从复位后就不前进。
原因：CPU 的 `halt` 接的是 `mem.exited`，而 `reg exited` 在 Verilog 里初值是 `x`，
于是 `if (!halt)` 里 `halt=x` → 条件为假 → `pc <= pc_next` 永不执行。
→ 在 `mem.v` 里加 `initial begin exited = 0; exit_code = 0; end`。
（这类"仿真专用初值"是行为级代码的常见做法，综合时会被忽略。）

### ④ `%lo()` 的进位补偿写错
最初的实现是 `lo = v & 0xFFF` 再按 12bit 符号扩展，等价于假设 `hi = v & 0xFFFFF000`。
但 `hi` 是**加 0x800 进位后**算的，于是 `0xFFFFAABB`、`0xDEADBEEF` 这种"低 12 位 ≥ 0x800"
的值会多加一次 0x1000。
→ 改成先算 `hi_val = ((v + 0x800) >> 12) << 12`，再 `lo = v - hi_val`（必落在 [-2048, 2047]）。

### ⑤ `?:` 让 `$signed() >>>` 退化成逻辑右移（Verilog 陷阱）
现象：`srai a0, a0, 2` 对 `0xFFFFFFF0` 得到 `0x3FFFFFFC`（逻辑右移的结果）。
CPU 里写的是 `wb = funct7[5] ? ($signed(rs1_v) >>> imm_i[4:0]) : (rs1_v >> imm_i[4:0]);`
—— 按 Verilog 语义，`?:` 两个分支有一个无符号，整个表达式就是无符号上下文，
`signed >>>` 的符号性被覆盖掉了。单独写 `y = $signed(a) >>> 2;` 是对的，放进 `?:` 就错。
→ 改成 `if (funct7[5]) ... else ...` 两个独立赋值语句。

### ⑥ `lui` 操作数语义搞错
`lui a0, 0x12345` 的 0x12345 是 **20 位立即数**，要左移 12 位；我先按"完整 32 位值"处理，
得到 `0x00012000`（应为 `0x12345000`）。
→ 编码时统一 `enc_u((imm & 0xFFFFF) << 12)`，同时把 `%hi()` 的返回值也改成 20 位形式，
保持 `lui rd, %hi(x)` 和 `li` 两套用法一致。

### ⑦ `$readmemh` 的噪音警告
`$readmemh` 读比 RAM 小的文件时会刷 `Not enough words in the file for the requested range`，
看着像错误。→ testbench 改用 `$fopen` + `$fscanf("%h")` 逐字读取，顺便打印实际载入的字数。

### 调试方法
全靠 `sim/trace_tb.v` 逐拍打印 PC/指令/访存信号，配合 `test.S` 里"失败就打印序号和期望值"
的 `check` 子程序，两次就把问题从"2 项失败"缩到具体指令。

---

## 8. 已知限制 / 下一步

- **单周期**：一拍执行一条指令，关键路径长，频率上不去。下一步可以做五级流水（IF/ID/EX/MEM/WB）+ 前递/停顿。
- **无异常/中断/CSR**：所以没有 `ecall`，退出用 MMIO 而不是 `tohost`。
- **无 M 扩展**：没有 `mul/div`，也没有 cache。
- **不兼容 riscv-tests**：那套测试需要 CSR、`tohost`、`ecall` 支持。
- **想跑 C 代码**：`brew install riscv64-elf-gcc`，加一个 `start.S`（设置 sp、调用 `main`、最后写退出 MMIO）
  和一个链接脚本（`.text` 放在 0x0），再补 `ecall` 支持即可；汇编器和 CPU 主体不用动。
- **想看波形**：`brew install --cask gtkwave`，tb 里加
  `initial begin $dumpfile("build/wave.vcd"); $dumpvars(0, tb); end`，再跑 `gtkwave build/wave.vcd`。

---

## 9. 验证结论

| 项目 | 结果 |
|---|---|
| `make run`（Hello + 算术自检） | ✅ 输出 `Hello, RISC-V!` / `sum(1..10) = 55  OK`，退出码 0，222 拍 |
| `make test`（32 项指令自测） | ✅ `fail=0x00000000`，退出码 0，388 拍 |
| 覆盖指令 | 上表全部基础整数指令 + 10 条伪指令 |
| 未验证 | M/A/F/D/C 扩展、CSR、异常、流水线、实际综合/时序 |

不支持：`fence` / `fence.i` / `ecall` / `ebreak` / CSR / M 扩展（`mul/div`）/ A / F / D / C 扩展。

