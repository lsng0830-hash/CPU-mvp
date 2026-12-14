//=============================================================================
// trace_tb.v - 调试用 testbench: 逐拍打印 PC / 指令 / 访存信号
//
// 用法: vvp build/trace +hex=build/demo.hex +max=60
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module trace_tb;

    reg clk   = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    wire [31:0] iaddr, inst;
    wire [31:0] daddr, dwdata, drdata;
    wire [3:0]  dwstrb;
    wire        dwe;
    wire [7:0]  tx_data;
    wire        tx_valid;
    wire        exited;
    wire [31:0] exit_code;

    mem #(.WORDS(16384)) u_mem (
        .clk(clk), .halt(exited),
        .iaddr(iaddr), .inst(inst),
        .daddr(daddr), .dwdata(dwdata), .dwstrb(dwstrb), .dwe(dwe),
        .drdata(drdata), .tx_data(tx_data), .tx_valid(tx_valid),
        .exited(exited), .exit_code(exit_code)
    );

    rv32i_cpu u_cpu (
        .clk(clk), .rst_n(rst_n), .halt(exited),
        .iaddr(iaddr), .inst(inst),
        .daddr(daddr), .dwdata(dwdata), .dwstrb(dwstrb), .dwe(dwe),
        .drdata(drdata)
    );

    reg [8*256-1:0] hexfile;
    integer max_cycles, n, fd, i;
    reg [31:0] w;

    initial begin
        n = 0;
        max_cycles = 40;
        if (!$value$plusargs("hex=%s", hexfile)) begin
            $display("用法: vvp trace +hex=<hex> [+max=N]");
            $finish;
        end
        if (!$value$plusargs("max=%d", max_cycles)) max_cycles = 40;

        fd = $fopen(hexfile, "r");
        i = 0;
        while ($fscanf(fd, "%h", w) == 1) begin
            u_mem.ram[i] = w;
            i = i + 1;
        end
        $fclose(fd);

        repeat (3) @(posedge clk);
        rst_n = 1'b1;
    end

    always @(posedge clk) begin
        if (rst_n) begin
            $display("pc=%08x inst=%08x | dwe=%b daddr=%08x dw=%08x strb=%b dr=%08x | x10=%08x x11=%08x",
                     iaddr, inst, dwe, daddr, dwdata, dwstrb, drdata,
                     u_cpu.regs[10], u_cpu.regs[11]);
            n = n + 1;
            if (n >= max_cycles) $finish;
        end
    end

endmodule
`default_nettype wire
