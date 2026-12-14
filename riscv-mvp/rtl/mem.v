//=============================================================================
// mem.v - 存储器 + MMIO (哈佛双端口)
//
//   0x0000_0000 .. 64KB-1 : 指令/数据共用的 RAM (字节可寻址, 小端)
//   0x1000_0000           : 写 = 打印一个字符 (模拟 UART TX)
//   0x1000_0004           : 写 = 程序退出, 低 8 位是退出码
//
// 读是组合逻辑, 写在时钟上升沿完成 (支持 sb/sh/sw 的字节使能)
//=============================================================================
`default_nettype none

module mem #(
    parameter integer WORDS = 16384        // 32bit 字数 = 64KB
)(
    input  wire        clk,
    input  wire        halt,        // CPU 已退出, 冻结存储器

    input  wire [31:0] iaddr,
    output wire [31:0] inst,

    input  wire [31:0] daddr,
    input  wire [31:0] dwdata,
    input  wire [3:0]  dwstrb,
    input  wire        dwe,
    output wire [31:0] drdata,

    output wire [7:0]  tx_data,
    output wire        tx_valid,
    output reg         exited,
    output reg  [31:0] exit_code
);

    localparam [31:0] MMIO_TX   = 32'h1000_0000;
    localparam [31:0] MMIO_EXIT = 32'h1000_0004;
    localparam [31:0] RAM_LAST  = WORDS * 4;

    reg [31:0] ram [0:WORDS-1];

    wire iok = (iaddr < RAM_LAST);
    wire dok = (daddr < RAM_LAST);

    assign inst   = iok ? ram[iaddr[31:2]] : 32'h0000_0013;  // 越界 -> NOP
    assign drdata = dok ? ram[daddr[31:2]] : 32'b0;

    assign tx_data  = dwdata[7:0];
    assign tx_valid = dwe && !halt && (daddr == MMIO_TX);

    initial begin               // 仿真初值: exited 必须是 0, 否则 halt=x
        exited    = 1'b0;
        exit_code = 32'b0;
    end

    reg [31:0] mask;
    always @(posedge clk) begin
        if (dwe && !halt) begin
            if (daddr == MMIO_EXIT) begin
                exited    <= 1'b1;
                exit_code <= dwdata;
            end else if (dok) begin
                mask = {{8{dwstrb[3]}}, {8{dwstrb[2]}},
                        {8{dwstrb[1]}}, {8{dwstrb[0]}}};
                ram[daddr[31:2]] <= (ram[daddr[31:2]] & ~mask) | (dwdata & mask);
            end
        end
    end

endmodule
`default_nettype wire
