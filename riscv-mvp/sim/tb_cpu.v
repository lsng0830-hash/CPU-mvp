//=============================================================================
// tb_cpu.v - 极简 testbench
//
// 用法: vvp build/sim +hex=build/demo.hex
//   - 用 $readmemh 把程序装进 mem.ram
//   - CPU 写 0x1000_0000 时, 把字符打到终端
//   - CPU 写 0x1000_0004 时结束仿真并打印退出码/周期数
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb;

    localparam integer MAX_CYCLES = 200_000;

    reg clk   = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;               // 100MHz

    wire [31:0] iaddr, inst;
    wire [31:0] daddr, dwdata, drdata;
    wire [3:0]  dwstrb;
    wire        dwe;
    wire [7:0]  tx_data;
    wire        tx_valid;
    wire        exited;
    wire [31:0] exit_code;

    mem #(.WORDS(16384)) u_mem (
        .clk      (clk),
        .halt     (exited),
        .iaddr    (iaddr),
        .inst     (inst),
        .daddr    (daddr),
        .dwdata   (dwdata),
        .dwstrb   (dwstrb),
        .dwe      (dwe),
        .drdata   (drdata),
        .tx_data  (tx_data),
        .tx_valid (tx_valid),
        .exited   (exited),
        .exit_code(exit_code)
    );

    rv32i_cpu u_cpu (
        .clk   (clk),
        .rst_n (rst_n),
        .halt  (exited),
        .iaddr (iaddr),
        .inst  (inst),
        .daddr (daddr),
        .dwdata(dwdata),
        .dwstrb(dwstrb),
        .dwe   (dwe),
        .drdata(drdata)
    );

    // MMIO 打印: CPU 写 0x1000_0000 就把字符输出到终端
    always @(posedge clk)
        if (rst_n && tx_valid)
            $write("%c", tx_data);

    reg [8*256-1:0] hexfile;
    integer cycles;
    integer fd, i;
    reg [31:0] w;

    initial begin
        cycles = 0;
        if (!$value$plusargs("hex=%s", hexfile)) begin
            $display("用法: vvp sim +hex=<程序 hex 文件>");
            $finish;
        end

        // 手工读 hex: 每行一个 32bit word (避免 $readmemh 的 "not enough words" 警告)
        fd = $fopen(hexfile, "r");
        if (fd == 0) begin
            $display("打不开 hex 文件: %0s", hexfile);
            $finish;
        end
        i = 0;
        while ($fscanf(fd, "%h", w) == 1) begin
            u_mem.ram[i] = w;
            i = i + 1;
        end
        $fclose(fd);
        $display("[load] %0d 个 word", i);

        repeat (3) @(posedge clk);
        rst_n = 1'b1;

        wait (exited);
        @(posedge clk);
        $display("\n[exit] code=%0d, cycles=%0d", exit_code, cycles);
        $finish;
    end

    always @(posedge clk) begin
        if (rst_n) begin
            cycles = cycles + 1;
            if (cycles > MAX_CYCLES) begin
                $display("\n[timeout] 超过 %0d 拍, PC=%08x", MAX_CYCLES, iaddr);
                $finish;
            end
        end
    end

endmodule
`default_nettype wire
