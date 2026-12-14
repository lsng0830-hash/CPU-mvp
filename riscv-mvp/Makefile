#------------------------------------------------------------------------------
# riscv-mvp Makefile
#   make        编译 + 运行 Hello demo
#   make test   运行指令覆盖自测 (fail=0 即全部通过)
#   make trace  逐拍打印 PC/指令/访存 (默认 40 拍, 可 TRACE_MAX=N)
#   make hex    只汇编程序
#   make clean  清理
#------------------------------------------------------------------------------
IVERILOG ?= iverilog
VVP      ?= vvp
PYTHON   ?= python3

BUILD     := build
PROG      ?= sw/demo.S
TEST      ?= sw/test.S
TRACE_MAX ?= 40
HEX       := $(BUILD)/$(basename $(notdir $(PROG))).hex
TEST_HEX  := $(BUILD)/test.hex

.PHONY: all run test trace hex sim clean

all: run

$(BUILD):
	@mkdir -p $(BUILD)

sim: $(BUILD)/sim
$(BUILD)/sim: rtl/rv32i_cpu.v rtl/mem.v sim/tb_cpu.v | $(BUILD)
	$(IVERILOG) -g2005 -o $@ rtl/rv32i_cpu.v rtl/mem.v sim/tb_cpu.v

$(BUILD)/trace: rtl/rv32i_cpu.v rtl/mem.v sim/trace_tb.v | $(BUILD)
	$(IVERILOG) -g2005 -o $@ rtl/rv32i_cpu.v rtl/mem.v sim/trace_tb.v

hex: $(HEX)
$(HEX): $(PROG) tools/asm.py | $(BUILD)
	$(PYTHON) tools/asm.py $(PROG) -o $@

$(TEST_HEX): $(TEST) tools/asm.py | $(BUILD)
	$(PYTHON) tools/asm.py $(TEST) -o $@

run: $(BUILD)/sim $(HEX)
	$(VVP) $(BUILD)/sim +hex=$(HEX)

test: $(BUILD)/sim $(TEST_HEX)
	$(VVP) $(BUILD)/sim +hex=$(TEST_HEX)

trace: $(BUILD)/trace $(HEX)
	$(VVP) $(BUILD)/trace +hex=$(HEX) +max=$(TRACE_MAX)

clean:
	rm -rf $(BUILD)
