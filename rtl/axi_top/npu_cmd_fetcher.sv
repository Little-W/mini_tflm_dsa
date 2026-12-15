// -----------------------------------------------------------------------------
// 模块文件: npu_cmd_fetcher.sv
// 功能说明: NPU 64-bit 硬件命令流提取器（Ethos-U 风格自主顺序解码与分发）
// -----------------------------------------------------------------------------
`default_nettype none

/* Ethos-U 风格硬件命令流预取器：通过 AXI4 突发读从共享内存拉取 64 位寄存器配置命令并写入内部寄存器端口。 */
module npu_cmd_fetcher #(
    parameter int unsigned BUS_WIDTH      = 64,
    parameter int unsigned AXI_ADDR_WIDTH = 32
) (
    input  wire                      clk,
    input  wire                      rst_n,

    /* 来自 npu_axil_reg_if 的启动控制与 NPU 状态 */
    input  wire                      i_start_pulse,
    input  wire [AXI_ADDR_WIDTH-1:0] i_base_addr,
    input  wire [15:0]               i_cmd_count,
    input  wire                      i_npu_busy,
    input  wire                      i_npu_sa_ready,
    input  wire                      i_core_axi_idle,
    input  wire                      i_npu_start_pending,
    input  wire [1:0]                i_npu_last_err,

    /* 反馈至 npu_axil_reg_if 的执行状态与内部寄存器写端口 */
    output wire                      o_cmd_busy,
    output wire                      o_cmd_done_pulse,
    output wire [1:0]                o_cmd_err,
    output wire [15:0]               o_cmd_rem,
    output wire                      o_reg_wr_valid,
    output wire [6:0]                o_reg_wr_idx,
    output wire [31:0]               o_reg_wr_data,

    /* AXI4 只读主接口（仅在核心空闲且命令流取指阶段占用） */
    output wire                      o_axi_active,
    output wire                      m_axi_arvalid,
    input  wire                      m_axi_arready,
    output wire [AXI_ADDR_WIDTH-1:0] m_axi_araddr,
    output wire [7:0]                m_axi_arlen,
    output wire [2:0]                m_axi_arsize,
    output wire [1:0]                m_axi_arburst,
    input  wire                      m_axi_rvalid,
    output wire                      m_axi_rready,
    input  wire [BUS_WIDTH-1:0]      m_axi_rdata,
    input  wire [1:0]                m_axi_rresp,
    input  wire                      m_axi_rlast
);

    localparam logic [1:0] CMD_WRITE_REG  = 2'b00;
    localparam logic [1:0] CMD_WAIT_IDLE  = 2'b01;
    localparam logic [1:0] CMD_END        = 2'b10;
    localparam logic [1:0] CMD_BURST_NEXT = 2'b11;

    localparam logic [1:0] ERR_NONE       = 2'b00;
    localparam logic [1:0] ERR_NPU_TASK   = 2'b01;
    localparam logic [1:0] ERR_AXI_BUS    = 2'b10;
    localparam logic [1:0] ERR_BAD_CFG    = 2'b11;

    localparam bit BUS_IS_64 = (BUS_WIDTH == 64);

    typedef enum logic [2:0] {
        ST_IDLE     = 3'd0,
        ST_WAIT_NPU = 3'd1,
        ST_AR_PREP  = 3'd2,
        ST_AR_REQ   = 3'd3,
        ST_R_DATA   = 3'd4
    } state_t;

    state_t                      state_q;
    logic [AXI_ADDR_WIDTH-1:0]   addr_q;
    logic [15:0]                 rem_q;
    logic [7:0]                  next_burst_cmds_q;
    logic [7:0]                  burst_cmds_q;
    logic                        check_npu_err_q;
    logic                        wait_npu_after_burst_q;
    logic                        end_after_burst_q;
    logic                        bus_err_q;
    logic                        done_pulse_q;
    logic [1:0]                  err_q;

    /* 32 位总线模式下组装 64 位命令的低 32 位锁存 */
    logic [31:0]                 lo_word_q;
    logic                        beat_hi_q;

    /* 计算本次突发的合法命令数：受限于剩余命令数、4KB 边界及 32 位总线最大拍数 */
    wire [9:0] cmds_to_4kb = 10'd512 - {1'b0, addr_q[11:3]};
    wire [7:0] max_4kb_cmds = (|cmds_to_4kb[9:8]) ? 8'd255 :
                              ((cmds_to_4kb[7:0] == 8'd0) ? 8'd1 : cmds_to_4kb[7:0]);
    wire [7:0] bus_cap_cmds = BUS_IS_64 ? 8'd255 : 8'd64;
    wire [7:0] rem_cap_cmds = (|rem_q[15:8]) ? 8'd255 : rem_q[7:0];
    wire [7:0] req_cmds_raw = (next_burst_cmds_q == 8'd0) ? 8'd1 : next_burst_cmds_q;

    wire [7:0] cap_step1 = (req_cmds_raw < rem_cap_cmds) ? req_cmds_raw : rem_cap_cmds;
    wire [7:0] cap_step2 = (cap_step1 < max_4kb_cmds)    ? cap_step1    : max_4kb_cmds;
    wire [7:0] eff_burst_cmds = (cap_step2 < bus_cap_cmds) ? cap_step2 : bus_cap_cmds;

    /* 从当前 AXI R 拍解析 64 位命令字 */
    wire        r_fire = (state_q == ST_R_DATA) && m_axi_rvalid;
    wire        cmd_beat_valid = BUS_IS_64 ? r_fire : (r_fire && beat_hi_q);
    wire [63:0] cmd_word = BUS_IS_64 ? 64'(m_axi_rdata) : {32'(m_axi_rdata), lo_word_q};

    wire [1:0]  cmd_op     = cmd_word[63:62];
    wire [11:0] cmd_offset = cmd_word[43:32];
    wire [31:0] cmd_data   = cmd_word[31:0];

    wire        cmd_rresp_err = (m_axi_rresp != 2'b00);
    wire        cmd_exec_ok   = cmd_beat_valid && !bus_err_q && !cmd_rresp_err &&
                                !end_after_burst_q && !wait_npu_after_burst_q;
    wire        cmd_in_range  = (cmd_offset[11:9] == 3'b000);
    wire        cmd_is_start  = cmd_in_range && (cmd_offset[8:2] == 7'h00) && cmd_data[0];

    wire        npu_ready_for_fetch = !i_npu_busy && i_npu_sa_ready &&
                                      i_core_axi_idle && !i_npu_start_pending;

    /* 内部寄存器写端口输出 */
    assign o_reg_wr_valid = cmd_exec_ok && (cmd_op == CMD_WRITE_REG) && cmd_in_range;
    assign o_reg_wr_idx   = cmd_offset[8:2];
    assign o_reg_wr_data  = cmd_data;

    /* 状态与 AXI 主接口输出 */
    assign o_cmd_busy       = (state_q != ST_IDLE);
    assign o_cmd_done_pulse = done_pulse_q;
    assign o_cmd_err        = err_q;
    assign o_cmd_rem        = rem_q;

    assign o_axi_active  = (state_q == ST_AR_REQ) || (state_q == ST_R_DATA);
    assign m_axi_arvalid = (state_q == ST_AR_REQ);
    assign m_axi_araddr  = addr_q;
    assign m_axi_arlen   = BUS_IS_64 ? (burst_cmds_q - 8'd1)
                                     : ({burst_cmds_q[6:0], 1'b0} - 8'd1);
    assign m_axi_arsize  = BUS_IS_64 ? 3'b011 : 3'b010;
    assign m_axi_arburst = 2'b01;
    assign m_axi_rready  = (state_q == ST_R_DATA);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q                <= ST_IDLE;
            addr_q                 <= '0;
            rem_q                  <= 16'd0;
            next_burst_cmds_q      <= 8'd1;
            burst_cmds_q           <= 8'd1;
            check_npu_err_q        <= 1'b0;
            wait_npu_after_burst_q <= 1'b0;
            end_after_burst_q      <= 1'b0;
            bus_err_q              <= 1'b0;
            done_pulse_q           <= 1'b0;
            err_q                  <= ERR_NONE;
            lo_word_q              <= 32'd0;
            beat_hi_q              <= 1'b0;
        end else begin
            done_pulse_q <= 1'b0;

            case (state_q)
                ST_IDLE: begin
                    if (i_start_pulse) begin
                        if ((i_cmd_count == 16'd0) || (|i_base_addr[2:0])) begin
                            err_q        <= ERR_BAD_CFG;
                            done_pulse_q <= 1'b1;
                        end else begin
                            addr_q                 <= i_base_addr;
                            rem_q                  <= i_cmd_count;
                            next_burst_cmds_q      <= 8'd1;
                            burst_cmds_q           <= 8'd1;
                            check_npu_err_q        <= 1'b0;
                            wait_npu_after_burst_q <= 1'b0;
                            end_after_burst_q      <= 1'b0;
                            bus_err_q              <= 1'b0;
                            err_q                  <= ERR_NONE;
                            beat_hi_q              <= 1'b0;
                            state_q                <= ST_WAIT_NPU;
                        end
                    end
                end

                ST_WAIT_NPU: begin
                    if (npu_ready_for_fetch) begin
                        if (check_npu_err_q && (i_npu_last_err != 2'b00)) begin
                            err_q        <= ERR_NPU_TASK;
                            done_pulse_q <= 1'b1;
                            state_q      <= ST_IDLE;
                        end else if (rem_q == 16'd0) begin
                            done_pulse_q <= 1'b1;
                            state_q      <= ST_IDLE;
                        end else begin
                            state_q <= ST_AR_PREP;
                        end
                    end
                end

                ST_AR_PREP: begin
                    burst_cmds_q           <= eff_burst_cmds;
                    next_burst_cmds_q      <= 8'd1;
                    wait_npu_after_burst_q <= 1'b0;
                    end_after_burst_q      <= 1'b0;
                    bus_err_q              <= 1'b0;
                    beat_hi_q              <= 1'b0;
                    state_q                <= ST_AR_REQ;
                end

                ST_AR_REQ: begin
                    if (m_axi_arready) begin
                        addr_q  <= addr_q + {{(AXI_ADDR_WIDTH-11){1'b0}}, burst_cmds_q, 3'b000};
                        rem_q   <= rem_q - {8'd0, burst_cmds_q};
                        state_q <= ST_R_DATA;
                    end
                end

                ST_R_DATA: begin
                    if (r_fire) begin
                        if (cmd_rresp_err) begin
                            bus_err_q <= 1'b1;
                        end

                        if (!BUS_IS_64) begin
                            if (!beat_hi_q) begin
                                lo_word_q <= 32'(m_axi_rdata);
                            end
                            beat_hi_q <= ~beat_hi_q;
                        end

                        if (cmd_exec_ok) begin
                            case (cmd_op)
                                CMD_WRITE_REG: begin
                                    if (cmd_is_start) begin
                                        wait_npu_after_burst_q <= 1'b1;
                                        check_npu_err_q        <= 1'b1;
                                    end
                                end
                                CMD_WAIT_IDLE: begin
                                    wait_npu_after_burst_q <= 1'b1;
                                    check_npu_err_q        <= 1'b1;
                                end
                                CMD_END: begin
                                    end_after_burst_q <= 1'b1;
                                end
                                CMD_BURST_NEXT: begin
                                    next_burst_cmds_q <= (cmd_data[7:0] == 8'd0) ? 8'd1 : cmd_data[7:0];
                                end
                                default: ;
                            endcase
                        end

                        if (m_axi_rlast) begin
                            if (bus_err_q || cmd_rresp_err) begin
                                err_q        <= ERR_AXI_BUS;
                                done_pulse_q <= 1'b1;
                                state_q      <= ST_IDLE;
                            end else if (end_after_burst_q || (cmd_exec_ok && (cmd_op == CMD_END))) begin
                                done_pulse_q <= 1'b1;
                                state_q      <= ST_IDLE;
                            end else if (wait_npu_after_burst_q ||
                                         (cmd_exec_ok && ((cmd_op == CMD_WAIT_IDLE) ||
                                                          ((cmd_op == CMD_WRITE_REG) && cmd_is_start)))) begin
                                state_q <= ST_WAIT_NPU;
                            end else if (rem_q == 16'd0) begin
                                done_pulse_q <= 1'b1;
                                state_q      <= ST_IDLE;
                            end else begin
                                state_q <= ST_AR_PREP;
                            end
                        end
                    end
                end

                default: begin
                    state_q <= ST_IDLE;
                end
            endcase
        end
    end

    wire unused_cmd_bits = ^{cmd_word[61:44], cmd_offset[1:0], cmd_data[31:8]};

endmodule
`default_nettype wire
