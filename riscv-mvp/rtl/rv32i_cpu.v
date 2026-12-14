//=============================================================================
// rv32i_cpu.v - 极简单周期 RV32I CPU (MVP)
//
// 结构: 单周期流水 (取指/译码/执行/访存/写回都在一拍内完成)
//       PC 是字节地址, 指令存储器与数据存储器分离 (哈佛结构)
// 指令子集 (RV32I 去掉 FENCE / ECALL / CSR / 异常):
//   LUI AUIPC JAL JALR
//   BEQ BNE BLT BGE BLTU BGEU
//   LB LH LW LBU LHU  /  SB SH SW
//   ADDI SLTI SLTIU XORI ORI ANDI SLLI SRLI SRAI
//   ADD SUB SLL SLT SLTU XOR SRL SRA OR AND
//
// 说明: 未实现的 opcode 当成 NOP; 无中断/异常; halt=1 时 CPU 冻结
//=============================================================================
`default_nettype none

module rv32i_cpu (
    input  wire        clk,
    input  wire        rst_n,       // 低电平有效复位
    input  wire        halt,        // 1 = 冻结 CPU (程序已退出)

    output wire [31:0] iaddr,       // 指令地址
    input  wire [31:0] inst,        // 指令数据

    output reg  [31:0] daddr,       // 数据地址
    output reg  [31:0] dwdata,      // 写数据
    output reg  [3:0]  dwstrb,      // 字节写使能
    output reg         dwe,         // 写使能
    input  wire [31:0] drdata       // 读数据
);

    //-------------------------------------------------------------------------
    // 架构状态
    //-------------------------------------------------------------------------
    reg [31:0] pc;
    reg [31:0] regs [0:31];         // x1..x31, x0 恒为 0

    assign iaddr = pc;

    //-------------------------------------------------------------------------
    // 译码 (字段拆分 + 立即数生成)
    //-------------------------------------------------------------------------
    wire [6:0] opcode = inst[6:0];
    wire [4:0] rd     = inst[11:7];
    wire [2:0] funct3 = inst[14:12];
    wire [4:0] rs1    = inst[19:15];
    wire [4:0] rs2    = inst[24:20];
    wire [6:0] funct7 = inst[31:25];

    localparam [6:0] OP_RTYPE  = 7'b0110011,
                     OP_ITYPE  = 7'b0010011,
                     OP_LOAD   = 7'b0000011,
                     OP_STORE  = 7'b0100011,
                     OP_BRANCH = 7'b1100011,
                     OP_LUI    = 7'b0110111,
                     OP_AUIPC  = 7'b0010111,
                     OP_JAL    = 7'b1101111,
                     OP_JALR   = 7'b1100111;

    wire [31:0] imm_i = {{20{inst[31]}}, inst[31:20]};
    wire [31:0] imm_s = {{20{inst[31]}}, inst[31:25], inst[11:7]};
    wire [31:0] imm_b = {{20{inst[31]}}, inst[7], inst[30:25], inst[11:8], 1'b0};
    wire [31:0] imm_u = {inst[31:12], 12'b0};
    wire [31:0] imm_j = {{12{inst[31]}}, inst[19:12], inst[20], inst[30:21], 1'b0};

    wire [31:0] rs1_v = (rs1 == 5'd0) ? 32'b0 : regs[rs1];
    wire [31:0] rs2_v = (rs2 == 5'd0) ? 32'b0 : regs[rs2];

    //-------------------------------------------------------------------------
    // 组合逻辑: ALU / 访存 / 分支 / 下一条 PC
    //-------------------------------------------------------------------------
    reg [31:0] wb;                  // 写回数据
    reg        rf_we;               // 寄存器写使能
    reg [31:0] pc_next;
    reg [31:0] lane;                // 按地址低位对齐后的读数据 (load 用)

    always @* begin
        wb      = 32'b0;
        rf_we   = 1'b0;
        daddr   = 32'b0;
        dwdata  = 32'b0;
        dwstrb  = 4'b0000;
        dwe     = 1'b0;
        pc_next = pc + 32'd4;       // 默认顺序执行

        case (opcode)
            //---------------- R 型算术/逻辑 ----------------
            OP_RTYPE: begin
                rf_we = 1'b1;
                case ({funct7, funct3})
                    {7'b0000000, 3'b000}: wb = rs1_v + rs2_v;                       // add
                    {7'b0100000, 3'b000}: wb = rs1_v - rs2_v;                       // sub
                    {7'b0000000, 3'b001}: wb = rs1_v << rs2_v[4:0];                 // sll
                    {7'b0000000, 3'b010}: wb = ($signed(rs1_v) <  $signed(rs2_v));  // slt
                    {7'b0000000, 3'b011}: wb = (rs1_v < rs2_v);                     // sltu
                    {7'b0000000, 3'b100}: wb = rs1_v ^ rs2_v;                       // xor
                    {7'b0000000, 3'b101}: wb = rs1_v >> rs2_v[4:0];                 // srl
                    {7'b0100000, 3'b101}: wb = $signed(rs1_v) >>> rs2_v[4:0];       // sra
                    {7'b0000000, 3'b110}: wb = rs1_v | rs2_v;                       // or
                    {7'b0000000, 3'b111}: wb = rs1_v & rs2_v;                       // and
                    default:              wb = 32'b0;
                endcase
            end

            //---------------- I 型算术/逻辑 ----------------
            OP_ITYPE: begin
                rf_we = 1'b1;
                case (funct3)
                    3'b000: wb = rs1_v + imm_i;                                     // addi
                    3'b010: wb = ($signed(rs1_v) < $signed(imm_i));                 // slti
                    3'b011: wb = (rs1_v < imm_i);                                   // sltiu
                    3'b100: wb = rs1_v ^ imm_i;                                     // xori
                    3'b110: wb = rs1_v | imm_i;                                     // ori
                    3'b111: wb = rs1_v & imm_i;                                     // andi
                    3'b001: wb = rs1_v << imm_i[4:0];                               // slli
                    3'b101: if (funct7[5])                                          // srai
                                wb = $signed(rs1_v) >>> imm_i[4:0];
                            else                                                // srli
                                wb = rs1_v >> imm_i[4:0];
                    default: wb = 32'b0;
                endcase
            end

            //---------------- 取数 ----------------
            OP_LOAD: begin
                daddr = rs1_v + imm_i;
                rf_we = 1'b1;
                lane  = drdata >> {daddr[1:0], 3'b000};     // 8 * addr[1:0]
                case (funct3)
                    3'b000: wb = {{24{lane[7]}},  lane[7:0]};                     // lb
                    3'b001: wb = {{16{lane[15]}}, lane[15:0]};                    // lh
                    3'b010: wb = drdata;                                          // lw
                    3'b100: wb = {24'b0, lane[7:0]};                              // lbu
                    3'b101: wb = {16'b0, lane[15:0]};                             // lhu
                    default: wb = 32'b0;
                endcase
            end

            //---------------- 存数 ----------------
            OP_STORE: begin
                daddr = rs1_v + imm_s;
                dwe   = 1'b1;
                case (funct3)
                    3'b000: begin                                               // sb
                        dwstrb = 4'b0001 << daddr[1:0];
                        dwdata = {4{rs2_v[7:0]}};
                    end
                    3'b001: begin                                               // sh
                        dwstrb = daddr[1] ? 4'b1100 : 4'b0011;
                        dwdata = {2{rs2_v[15:0]}};
                    end
                    default: begin                                              // sw
                        dwstrb = 4'b1111;
                        dwdata = rs2_v;
                    end
                endcase
            end

            //---------------- 分支 ----------------
            OP_BRANCH: begin
                case (funct3)
                    3'b000: pc_next = (rs1_v == rs2_v) ? pc + imm_b : pc + 4;
                    3'b001: pc_next = (rs1_v != rs2_v) ? pc + imm_b : pc + 4;
                    3'b100: pc_next = ($signed(rs1_v) <  $signed(rs2_v)) ? pc + imm_b : pc + 4;
                    3'b101: pc_next = ($signed(rs1_v) >= $signed(rs2_v)) ? pc + imm_b : pc + 4;
                    3'b110: pc_next = (rs1_v <  rs2_v) ? pc + imm_b : pc + 4;
                    3'b111: pc_next = (rs1_v >= rs2_v) ? pc + imm_b : pc + 4;
                    default: ;
                endcase
            end

            //---------------- 跳转 / 高位立即数 ----------------
            OP_JAL: begin
                rf_we   = 1'b1;
                wb      = pc + 32'd4;
                pc_next = pc + imm_j;
            end
            OP_JALR: begin
                rf_we   = 1'b1;
                wb      = pc + 32'd4;
                pc_next = (rs1_v + imm_i) & 32'hFFFF_FFFE;
            end
            OP_LUI: begin
                rf_we = 1'b1;
                wb    = imm_u;
            end
            OP_AUIPC: begin
                rf_we = 1'b1;
                wb    = pc + imm_u;
            end

            default: ;                  // 非法指令 -> NOP
        endcase
    end

    //-------------------------------------------------------------------------
    // 时序: PC 与寄存器堆
    //-------------------------------------------------------------------------
    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc <= 32'b0;
            for (k = 0; k < 32; k = k + 1)
                regs[k] <= 32'b0;
        end else if (!halt) begin
            pc <= pc_next;
            if (rf_we && (rd != 5'd0))
                regs[rd] <= wb;
        end
    end

endmodule
`default_nettype wire
