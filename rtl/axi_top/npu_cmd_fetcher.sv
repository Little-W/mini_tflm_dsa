// -----------------------------------------------------------------------------
// 模块文件: npu_cmd_fetcher.sv
// 功能说明: NPU 64-bit 硬件命令流提取器（带分布式预取 FIFO 与批量突发取指）
// -----------------------------------------------------------------------------
`default_nettype none

/* Ethos-U 风格硬件命令流预取器：通过批量 AXI4 突发读预取 64 位寄存器配置命令，
   当前层命令直通下发，同突发内后续层命令缓存在 64 深度分布式预取 FIFO 中以消除层间取指气泡。 */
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

    localparam bit          BUS_IS_64      = (BUS_WIDTH == 64);
    localparam int unsigned FIFO_AW        = 6;
    localparam int unsigned FIFO_DEPTH     = (1 << FIFO_AW);
    localparam logic [6:0]  MAX_BURST_CMDS = BUS_IS_64 ? 7'd64 : 7'd32;

    typedef enum logic [2:0] {
        ST_IDLE     = 3'd0,
        ST_WAIT_NPU = 3'd1,
        ST_AR_PREP  = 3'd2,
        ST_AR_REQ   = 3'd3,
        ST_R_DATA   = 3'd4,
        ST_EXEC     = 3'd5
    } state_t;

    state_t                      state_q;
    logic                        axi_active_q;
    logic [AXI_ADDR_WIDTH-1:0]   addr_q;
    logic [15:0]                 fetch_rem_q;
    logic [15:0]                 exec_rem_q;
    logic [6:0]                  burst_cmds_q;
    logic                        check_npu_err_q;
    logic                        wait_npu_after_burst_q;
    logic                        end_after_burst_q;
    logic                        bus_err_q;
    logic                        done_pulse_q;
    logic [1:0]                  err_q;
    logic                        reg_wr_valid_q;
    logic [6:0]                  reg_wr_idx_q;
    logic [31:0]                 reg_wr_data_q;

    /* 32 位总线模式下组装 64 位命令的低 32 位锁存 */
    logic [31:0]                 lo_word_q;
    logic                        beat_hi_q;

    /* 分布式 RAM 命令预取 FIFO（64x64-bit，0 BRAM，异步读单拍发射） */
    logic [63:0] fifo_mem [0:FIFO_DEPTH-1];
    logic [FIFO_AW:0]            fifo_wr_ptr_q;
    logic [FIFO_AW:0]            fifo_rd_ptr_q;

    wire fifo_empty         = (fifo_wr_ptr_q == fifo_rd_ptr_q);
    wire [FIFO_AW:0] fifo_rd_ptr_next = fifo_rd_ptr_q + (FIFO_AW+1)'(1);
    wire fifo_will_be_empty = (fifo_rd_ptr_next == fifo_wr_ptr_q);
    wire [63:0] fifo_rd_word = fifo_mem[fifo_rd_ptr_q[FIFO_AW-1:0]];

    /* 简化后的突发长度计算：仅比较剩余未取命令数、4KB 边界与 64 条上限 */
    wire       near_4kb_hi    = (&addr_q[11:9]);
    wire [6:0] max_4kb_cmds   = near_4kb_hi ? (7'd64 - {1'b0, addr_q[8:3]}) : 7'd64;
    wire [6:0] rem_cap_cmds   = (|fetch_rem_q[15:6]) ? 7'd64 : fetch_rem_q[6:0];
    wire [6:0] cap_step1      = (rem_cap_cmds < max_4kb_cmds) ? rem_cap_cmds : max_4kb_cmds;
    wire [6:0] eff_burst_cmds = (cap_step1 < MAX_BURST_CMDS) ? cap_step1 : MAX_BURST_CMDS;

    /* 从 AXI R 拍或预取 FIFO 统一解码 64 位命令字 */
    wire        r_fire         = (state_q == ST_R_DATA) && m_axi_rvalid;
    wire        r_cmd_valid    = BUS_IS_64 ? r_fire : (r_fire && beat_hi_q);
    wire [63:0] r_cmd_word     = BUS_IS_64 ? 64'(m_axi_rdata) : {32'(m_axi_rdata), lo_word_q};
    wire        exec_from_fifo = (state_q == ST_EXEC);

    wire [63:0] active_cmd_word = exec_from_fifo ? fifo_rd_word : r_cmd_word;
    wire [1:0]  cmd_op          = active_cmd_word[63:62];
    wire [11:0] cmd_offset      = active_cmd_word[43:32];
    wire [31:0] cmd_data        = active_cmd_word[31:0];

    wire        cmd_rresp_err   = (m_axi_rresp != 2'b00);
    wire        r_exec_ok       = r_cmd_valid && !bus_err_q && !cmd_rresp_err &&
                                  !end_after_burst_q && !wait_npu_after_burst_q;
    wire        r_push_fifo     = r_cmd_valid && !bus_err_q && !cmd_rresp_err &&
                                  !end_after_burst_q && wait_npu_after_burst_q;
    wire        cmd_exec_ok     = exec_from_fifo || r_exec_ok;
    wire        cmd_in_range    = (cmd_offset[11:9] == 3'b000);
    wire        cmd_is_start    = cmd_in_range && (cmd_offset[8:2] == 7'h00) && cmd_data[0];

    wire        npu_ready_for_fetch = !reg_wr_valid_q && !i_npu_busy && i_npu_sa_ready &&
                                      i_core_axi_idle && !i_npu_start_pending;

    /* 内部寄存器写端口单拍寄存输出（切断 fifo_mem/FSM 至 npu_axil_reg_if 的跨模块组合路径） */
    wire        reg_wr_fire = cmd_exec_ok && (cmd_op == CMD_WRITE_REG) && cmd_in_range;
    assign o_reg_wr_valid = reg_wr_valid_q;
    assign o_reg_wr_idx   = reg_wr_idx_q;
    assign o_reg_wr_data  = reg_wr_data_q;

    /* 状态与 AXI 主接口输出 */
    assign o_cmd_busy       = (state_q != ST_IDLE) || reg_wr_valid_q;
    assign o_cmd_done_pulse = done_pulse_q;
    assign o_cmd_err        = err_q;
    assign o_cmd_rem        = exec_rem_q;

    assign o_axi_active  = axi_active_q;
    assign m_axi_arvalid = (state_q == ST_AR_REQ);
    assign m_axi_araddr  = addr_q;
    assign m_axi_arlen   = BUS_IS_64 ? ({1'b0, burst_cmds_q} - 8'd1)
                                     : ({burst_cmds_q, 1'b0} - 8'd1);
    assign m_axi_arsize  = BUS_IS_64 ? 3'b011 : 3'b010;
    assign m_axi_arburst = 2'b01;
    assign m_axi_rready  = (state_q == ST_R_DATA);

    /* 预取 FIFO 存储与数据通路寄存器（同步更新、无异步复位，削减 FDCE） */
    always_ff @(posedge clk) begin
        if (reg_wr_fire) begin
            reg_wr_idx_q  <= cmd_offset[8:2];
            reg_wr_data_q <= cmd_data;
        end
        if (r_push_fifo) begin
            fifo_mem[fifo_wr_ptr_q[FIFO_AW-1:0]] <= r_cmd_word;
        end

        case (state_q)
            ST_IDLE: begin
                if (i_start_pulse && !((i_cmd_count == 16'd0) || (|i_base_addr[2:0]))) begin
                    addr_q       <= i_base_addr;
                    fetch_rem_q  <= i_cmd_count;
                    exec_rem_q   <= i_cmd_count;
                    burst_cmds_q <= 7'd1;
                end
            end

            ST_AR_PREP: begin
                burst_cmds_q <= eff_burst_cmds;
            end

            ST_AR_REQ: begin
                if (m_axi_arready) begin
                    addr_q      <= addr_q + {{(AXI_ADDR_WIDTH-10){1'b0}}, burst_cmds_q, 3'b000};
                    fetch_rem_q <= fetch_rem_q - {9'd0, burst_cmds_q};
                end
            end

            ST_R_DATA: begin
                if (r_fire) begin
                    if (!BUS_IS_64 && !beat_hi_q) begin
                        lo_word_q <= 32'(m_axi_rdata);
                    end
                    if (r_exec_ok) begin
                        exec_rem_q <= exec_rem_q - 16'd1;
                    end
                end
            end

            ST_EXEC: begin
                exec_rem_q <= exec_rem_q - 16'd1;
            end

            default: ;
        endcase
    end

    /* 控制状态与指针寄存器 */
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q                <= ST_IDLE;
            axi_active_q           <= 1'b0;
            check_npu_err_q        <= 1'b0;
            wait_npu_after_burst_q <= 1'b0;
            end_after_burst_q      <= 1'b0;
            bus_err_q              <= 1'b0;
            done_pulse_q           <= 1'b0;
            err_q                  <= ERR_NONE;
            reg_wr_valid_q         <= 1'b0;
            beat_hi_q              <= 1'b0;
            fifo_wr_ptr_q          <= '0;
            fifo_rd_ptr_q          <= '0;
        end else begin
            done_pulse_q   <= 1'b0;
            reg_wr_valid_q <= reg_wr_fire;

            case (state_q)
                ST_IDLE: begin
                    axi_active_q <= 1'b0;
                    if (i_start_pulse) begin
                        if ((i_cmd_count == 16'd0) || (|i_base_addr[2:0])) begin
                            err_q        <= ERR_BAD_CFG;
                            done_pulse_q <= 1'b1;
                        end else begin
                            check_npu_err_q        <= 1'b0;
                            wait_npu_after_burst_q <= 1'b0;
                            end_after_burst_q      <= 1'b0;
                            bus_err_q              <= 1'b0;
                            err_q                  <= ERR_NONE;
                            beat_hi_q              <= 1'b0;
                            fifo_wr_ptr_q          <= '0;
                            fifo_rd_ptr_q          <= '0;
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
                        end else if (!fifo_empty) begin
                            state_q <= ST_EXEC;
                        end else if (fetch_rem_q == 16'd0) begin
                            done_pulse_q <= 1'b1;
                            state_q      <= ST_IDLE;
                        end else begin
                            state_q <= ST_AR_PREP;
                        end
                    end
                end

                ST_AR_PREP: begin
                    wait_npu_after_burst_q <= 1'b0;
                    end_after_burst_q      <= 1'b0;
                    bus_err_q              <= 1'b0;
                    beat_hi_q              <= 1'b0;
                    axi_active_q           <= 1'b1;
                    state_q                <= ST_AR_REQ;
                end

                ST_AR_REQ: begin
                    if (m_axi_arready) begin
                        state_q <= ST_R_DATA;
                    end
                end

                ST_R_DATA: begin
                    if (r_fire) begin
                        if (cmd_rresp_err) begin
                            bus_err_q <= 1'b1;
                        end

                        if (!BUS_IS_64) begin
                            beat_hi_q <= ~beat_hi_q;
                        end

                        if (r_exec_ok) begin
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
                                    /* 批量预取模式下作为单拍 NOP 跳过，保持流格式向后兼容 */
                                end
                                default: ;
                            endcase
                        end else if (r_push_fifo) begin
                            fifo_wr_ptr_q <= fifo_wr_ptr_q + (FIFO_AW+1)'(1);
                        end

                        if (m_axi_rlast) begin
                            axi_active_q <= 1'b0;
                            if (bus_err_q || cmd_rresp_err) begin
                                err_q        <= ERR_AXI_BUS;
                                done_pulse_q <= 1'b1;
                                state_q      <= ST_IDLE;
                            end else if (end_after_burst_q || (r_exec_ok && (cmd_op == CMD_END))) begin
                                done_pulse_q <= 1'b1;
                                state_q      <= ST_IDLE;
                            end else if (wait_npu_after_burst_q ||
                                         (r_exec_ok && ((cmd_op == CMD_WAIT_IDLE) ||
                                                        ((cmd_op == CMD_WRITE_REG) && cmd_is_start)))) begin
                                state_q <= ST_WAIT_NPU;
                            end else if (fetch_rem_q == 16'd0) begin
                                done_pulse_q <= 1'b1;
                                state_q      <= ST_IDLE;
                            end else begin
                                state_q <= ST_AR_PREP;
                            end
                        end
                    end
                end

                ST_EXEC: begin
                    fifo_rd_ptr_q <= fifo_rd_ptr_next;

                    case (cmd_op)
                        CMD_END: begin
                            done_pulse_q <= 1'b1;
                            state_q      <= ST_IDLE;
                        end
                        CMD_WAIT_IDLE: begin
                            check_npu_err_q <= 1'b1;
                            state_q         <= ST_WAIT_NPU;
                        end
                        CMD_WRITE_REG: begin
                            if (cmd_is_start) begin
                                check_npu_err_q <= 1'b1;
                                state_q         <= ST_WAIT_NPU;
                            end else if (fifo_will_be_empty) begin
                                if (fetch_rem_q == 16'd0) begin
                                    done_pulse_q <= 1'b1;
                                    state_q      <= ST_IDLE;
                                end else begin
                                    state_q <= ST_AR_PREP;
                                end
                            end
                        end
                        default: begin
                            if (fifo_will_be_empty) begin
                                if (fetch_rem_q == 16'd0) begin
                                    done_pulse_q <= 1'b1;
                                    state_q      <= ST_IDLE;
                                end else begin
                                    state_q <= ST_AR_PREP;
                                end
                            end
                        end
                    endcase
                end

                default: begin
                    axi_active_q <= 1'b0;
                    state_q      <= ST_IDLE;
                end
            endcase
        end
    end

    wire unused_cmd_bits = ^{active_cmd_word[61:44], cmd_offset[1:0], cmd_data[31:8], CMD_BURST_NEXT};

endmodule
`default_nettype wire
