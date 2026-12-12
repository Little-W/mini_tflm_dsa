// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps

// 系统级 LCV-QZO-Int 片上学习仿真测试台
// 验证对象: npu_axil_top (SIZE=16, BUS_WIDTH=32, ENABLE_VECTOR_ENGINE=1) + conv_test_axi_memory
// 覆盖项:
//   1) 正常推理零回归测试 (16x16 INT8 GEMM + VPU ADD_S8)
//   2) DfT / LBIST 共享 LFSR 隔离与全零种子保护测试
//   3) 完整多步 LCV-QZO-Int 片上学习闭环 (Phase 0 / 0.5 / 1 / 2) 逐比特 0-LSB 对拍与 Loss 收敛验证
module tb_npu_zo_system;
    localparam int SIZE      = 16;
    localparam int BUS_WIDTH = 32;
    localparam int WORDS     = 131072;

    // AXI-Lite CSR 字节地址
    localparam logic [15:0] ADDR_CTRL         = 16'h0000;
    localparam logic [15:0] ADDR_STATUS       = 16'h0004;
    localparam logic [15:0] ADDR_LHS_BASE     = 16'h0010;
    localparam logic [15:0] ADDR_RHS_BASE     = 16'h0014;
    localparam logic [15:0] ADDR_DST_BASE     = 16'h0018;
    localparam logic [15:0] ADDR_BIAS_BASE    = 16'h001c;
    localparam logic [15:0] ADDR_K            = 16'h0020;
    localparam logic [15:0] ADDR_N            = 16'h0024;
    localparam logic [15:0] ADDR_M            = 16'h0028;
    localparam logic [15:0] ADDR_LHS_STRIDE   = 16'h002c;
    localparam logic [15:0] ADDR_RHS_STRIDE   = 16'h0030;
    localparam logic [15:0] ADDR_DST_STRIDE   = 16'h0034;
    localparam logic [15:0] ADDR_LHS_ZP       = 16'h0038;
    localparam logic [15:0] ADDR_RHS_ZP       = 16'h003c;
    localparam logic [15:0] ADDR_DST_ZP       = 16'h0040;
    localparam logic [15:0] ADDR_Q_MULT       = 16'h0044;
    localparam logic [15:0] ADDR_Q_SHIFT      = 16'h0048;
    localparam logic [15:0] ADDR_ACT_MIN      = 16'h004c;
    localparam logic [15:0] ADDR_ACT_MAX      = 16'h0050;
    localparam logic [15:0] ADDR_IA_REUSE     = 16'h0054;
    localparam logic [15:0] ADDR_W_REUSE      = 16'h0058;
    localparam logic [15:0] ADDR_DATAFLOW     = 16'h005c;
    localparam logic [15:0] ADDR_ROW_GROUPS   = 16'h0060;
    localparam logic [15:0] ADDR_ROW_TAIL     = 16'h0064;
    localparam logic [15:0] ADDR_COL_GROUPS   = 16'h0068;
    localparam logic [15:0] ADDR_COL_TAIL     = 16'h006c;
    localparam logic [15:0] ADDR_VECTOR_OP    = 16'h00b0;
    localparam logic [15:0] ADDR_VECTOR_LEN   = 16'h00b4;
    localparam logic [15:0] ADDR_ADD_IN1_MULT = 16'h00cc;
    localparam logic [15:0] ADDR_ADD_IN1_SHF  = 16'h00d0;
    localparam logic [15:0] ADDR_ADD_IN2_MULT = 16'h00d4;
    localparam logic [15:0] ADDR_ADD_IN2_SHF  = 16'h00d8;
    localparam logic [15:0] ADDR_ADD_LSHIFT   = 16'h00dc;
    localparam logic [15:0] ADDR_ZO_CTRL      = 16'h0140;
    localparam logic [15:0] ADDR_ZO_SEED      = 16'h0144;
    localparam logic [15:0] ADDR_ZO_SCALAR    = 16'h0148;
    localparam logic [15:0] ADDR_ZO_CLZ_STAT  = 16'h014c;

    // 内存映射 (全部 64B 对齐)
    localparam logic [31:0] MEM_X_BASE        = 32'h0000_1000; // 16x16 INT8 输入 X (256B)
    localparam logic [31:0] MEM_W_BASE        = 32'h0000_2000; // 16x16 INT8 权重 W_q (256B)
    localparam logic [31:0] MEM_M_BASE        = 32'h0000_3000; // 16x16 INT16 动量 m (512B)
    localparam logic [31:0] MEM_Y_BASE        = 32'h0000_4000; // 16x16 INT8 输出 Y (256B)
    localparam logic [31:0] MEM_BIAS_BASE     = 32'h0000_5000; // 16x INT32 偏置 (64B)
    localparam logic [31:0] MEM_VPU_A_BASE    = 32'h0000_6000; // VPU ADD_S8 输入 A
    localparam logic [31:0] MEM_VPU_B_BASE    = 32'h0000_6100; // VPU ADD_S8 输入 B
    localparam logic [31:0] MEM_VPU_O_BASE    = 32'h0000_6200; // VPU ADD_S8 输出

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic rst_n = 1'b0;
    logic lbist_en = 1'b0;
    wire [31:0] zo_lfsr_state;
    wire irq, npu_busy;

    // AXI-Lite 信号
    logic [15:0] awaddr = '0;
    logic [2:0]  awprot = '0;
    logic        awvalid = 1'b0;
    wire         awready;
    logic [31:0] wdata = '0;
    logic [3:0]  wstrb = 4'hF;
    logic        wvalid = 1'b0;
    wire         wready;
    wire [1:0]   bresp;
    wire         bvalid;
    logic        bready = 1'b1;
    logic [15:0] araddr = '0;
    logic [2:0]  arprot = '0;
    logic        arvalid = 1'b0;
    wire         arready;
    wire [31:0]  rdata;
    wire [1:0]   rresp;
    wire         rvalid;
    logic        rready = 1'b1;

    // AXI4 主接口信号
    wire        m_arvalid, m_arready, m_rvalid, m_rready, m_rlast;
    wire [31:0] m_araddr, m_rdata;
    wire [7:0]  m_arlen;
    wire [2:0]  m_arsize, m_arprot;
    wire [1:0]  m_arburst, m_arlock, m_rresp;
    wire [3:0]  m_arcache;

    wire        m_awvalid, m_awready, m_wvalid, m_wready, m_wlast, m_bvalid, m_bready;
    wire [31:0] m_awaddr, m_wdata;
    wire [3:0]  m_wstrb, m_awcache;
    wire [7:0]  m_awlen;
    wire [2:0]  m_awsize, m_awprot;
    wire [1:0]  m_awburst, m_awlock, m_bresp;

    logic [31:0] dummy_other_lo [4] = '{default:'0};
    logic [31:0] dummy_other_hi [4] = '{default:'0};
    wire         mem_err_inj;
    wire [63:0]  mem_rd_b, mem_in_rd_b, mem_rd_req, mem_wr_b;

    npu_axil_top #(
        .SIZE(SIZE),
        .BUS_WIDTH(BUS_WIDTH),
        .AXI_ADDR_WIDTH(32),
        .NPU_ADDR_WIDTH(19),
        .PS_COMPRESS_ENABLE(1'b1),
        .SHARED_BANK_BYTES(8192),
        .SHARED_BANK_COUNT(7),
        .ENABLE_VECTOR_ENGINE(1),
        .VECTOR_PE_COUNT(8),
        .ENABLE_CLOCK_GATING(1)
    ) u_dut (
        .clk(clk),
        .rst_n(rst_n),
        .s_axil_awaddr(awaddr), .s_axil_awprot(awprot), .s_axil_awvalid(awvalid), .s_axil_awready(awready),
        .s_axil_wdata(wdata), .s_axil_wstrb(wstrb), .s_axil_wvalid(wvalid), .s_axil_wready(wready),
        .s_axil_bresp(bresp), .s_axil_bvalid(bvalid), .s_axil_bready(bready),
        .s_axil_araddr(araddr), .s_axil_arprot(arprot), .s_axil_arvalid(arvalid), .s_axil_arready(arready),
        .s_axil_rdata(rdata), .s_axil_rresp(rresp), .s_axil_rvalid(rvalid), .s_axil_rready(rready),
        .m_axi_arvalid(m_arvalid), .m_axi_arready(m_arready), .m_axi_araddr(m_araddr),
        .m_axi_arcache(m_arcache), .m_axi_arprot(m_arprot), .m_axi_arlock(m_arlock),
        .m_axi_arburst(m_arburst), .m_axi_arlen(m_arlen), .m_axi_arsize(m_arsize),
        .m_axi_awvalid(m_awvalid), .m_axi_awready(m_awready), .m_axi_awaddr(m_awaddr),
        .m_axi_awcache(m_awcache), .m_axi_awprot(m_awprot), .m_axi_awlock(m_awlock),
        .m_axi_awburst(m_awburst), .m_axi_awlen(m_awlen), .m_axi_awsize(m_awsize),
        .m_axi_rvalid(m_rvalid), .m_axi_rready(m_rready), .m_axi_rdata(m_rdata),
        .m_axi_rresp(m_rresp), .m_axi_rlast(m_rlast),
        .m_axi_wvalid(m_wvalid), .m_axi_wready(m_wready), .m_axi_wdata(m_wdata),
        .m_axi_wstrb(m_wstrb), .m_axi_wlast(m_wlast),
        .m_axi_bvalid(m_bvalid), .m_axi_bready(m_bready), .m_axi_bresp(m_bresp),
        .irq(irq),
        .npu_busy(npu_busy),
        .i_lbist_en(lbist_en),
        .o_zo_lfsr_state(zo_lfsr_state)
    );

    conv_test_axi_memory #(
        .WORDS(WORDS),
        .BUS_WIDTH(BUS_WIDTH),
        .READ_BEAT_CYCLES(1),
        .READ_FIRST_LATENCY(2),
        .PIPELINED_READ(1'b1)
    ) u_mem (
        .clk(clk), .rst_n(rst_n), .new_job(1'b0),
        .protect_input(1'b0), .inject_error(1'b0), .inject_write_error(1'b0),
        .input_lo(32'h0), .input_hi(32'h0),
        .other_lo(dummy_other_lo), .other_hi(dummy_other_hi),
        .error_injected(mem_err_inj),
        .read_bytes(mem_rd_b), .input_read_bytes(mem_in_rd_b),
        .read_requests(mem_rd_req), .write_bytes(mem_wr_b),
        .arvalid(m_arvalid), .arready(m_arready), .araddr(m_araddr), .arlen(m_arlen),
        .arsize(m_arsize), .arburst(m_arburst),
        .rvalid(m_rvalid), .rready(m_rready), .rdata(m_rdata), .rresp(m_rresp), .rlast(m_rlast),
        .awvalid(m_awvalid), .awready(m_awready), .awaddr(m_awaddr), .awlen(m_awlen),
        .awsize(m_awsize), .awburst(m_awburst),
        .wvalid(m_wvalid), .wready(m_wready), .wdata(m_wdata), .wstrb(m_wstrb), .wlast(m_wlast),
        .bvalid(m_bvalid), .bready(m_bready), .bresp(m_bresp)
    );

    // -------------------------------------------------------------------------
    // AXI-Lite 读写辅助任务
    // -------------------------------------------------------------------------
    task automatic axil_write(input logic [15:0] addr, input logic [31:0] data);
        bit aw_done, w_done;
        @(negedge clk);
        awaddr  = addr;
        awvalid = 1'b1;
        wdata   = data;
        wstrb   = 4'hF;
        wvalid  = 1'b1;
        bready  = 1'b1;
        aw_done = 0;
        w_done  = 0;
        while (!aw_done || !w_done) begin
            @(posedge clk);
            if (awvalid && awready) aw_done = 1;
            if (wvalid && wready)   w_done  = 1;
            @(negedge clk);
            if (aw_done) awvalid = 1'b0;
            if (w_done)  wvalid  = 1'b0;
        end
        while (!bvalid) @(posedge clk);
        @(negedge clk);
    endtask

    task automatic axil_write_strb(input logic [15:0] addr, input logic [31:0] data, input logic [3:0] strb);
        bit aw_done, w_done;
        @(negedge clk);
        awaddr  = addr;
        awvalid = 1'b1;
        wdata   = data;
        wstrb   = strb;
        wvalid  = 1'b1;
        bready  = 1'b1;
        aw_done = 0;
        w_done  = 0;
        while (!aw_done || !w_done) begin
            @(posedge clk);
            if (awvalid && awready) aw_done = 1;
            if (wvalid && wready)   w_done  = 1;
            @(negedge clk);
            if (aw_done) awvalid = 1'b0;
            if (w_done)  wvalid  = 1'b0;
        end
        while (!bvalid) @(posedge clk);
        @(negedge clk);
    endtask

    task automatic axil_read(input logic [15:0] addr, output logic [31:0] data);
        @(negedge clk);
        araddr  = addr;
        arvalid = 1'b1;
        rready  = 1'b1;
        @(posedge clk);
        while (!arready) @(posedge clk);
        @(negedge clk);
        arvalid = 1'b0;
        while (!rvalid) @(posedge clk);
        data = rdata;
        @(negedge clk);
    endtask

    task automatic wait_npu_done(output logic [1:0] err_out, input string tag);
        logic [31:0] st;
        int timeout = 0;
        st = 32'h0;
        while (!st[2]) begin
            axil_read(ADDR_STATUS, st);
            timeout++;
            if (timeout > 20000) begin
                $fatal(1, "[TIMEOUT] %s: STATUS=0x%08x busy=%0d", tag, st, npu_busy);
            end
        end
        err_out = st[4:3];
        // W1C 清除 done_sticky
        axil_write(ADDR_STATUS, 32'h0000_0004);
        if (err_out != 2'b00) begin
            $display("  [DIAG] tiling_inv=%0d conv_inv=%0d ps_cap_inv=%0d ext_r=%0d ext_w=%0d alloc_inv=%0d ia_banks=%0d",
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.o_tiling_invalid,
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.conv_config_invalid,
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.ps_capacity_config_invalid,
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.ext_r_legal,
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.ext_w_legal,
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.o_shared_allocation_invalid,
                u_dut.u_npu_top.u_matrix_engine.u_task_configuration.o_shared_ia_banks_q);
            $fatal(1, "[ERROR] %s: NPU reported err_code=%0d (STATUS=0x%08x)", tag, err_out, st);
        end
    endtask

    // -------------------------------------------------------------------------
    // 内存字节 / 半字 / 字读写辅助函数
    // -------------------------------------------------------------------------
    function automatic void mem_write_i8(input logic [31:0] addr, input logic signed [7:0] val);
        int widx = addr >> 2;
        int bidx = addr[1:0];
        u_mem.mem[widx][bidx*8 +: 8] = val;
    endfunction

    function automatic logic signed [7:0] mem_read_i8(input logic [31:0] addr);
        int widx = addr >> 2;
        int bidx = addr[1:0];
        return $signed(u_mem.mem[widx][bidx*8 +: 8]);
    endfunction

    function automatic void mem_write_i16(input logic [31:0] addr, input logic signed [15:0] val);
        mem_write_i8(addr,     val[7:0]);
        mem_write_i8(addr + 1, val[15:8]);
    endfunction

    function automatic logic signed [15:0] mem_read_i16(input logic [31:0] addr);
        logic [7:0] lo, hi;
        lo = mem_read_i8(addr);
        hi = mem_read_i8(addr + 1);
        return $signed({hi, lo});
    endfunction

    function automatic void mem_write_i32(input logic [31:0] addr, input logic signed [31:0] val);
        u_mem.mem[addr >> 2] = val;
    endfunction

    // -------------------------------------------------------------------------
    // 比特精确黄金参考函数 (与硬件 0-LSB 对拍)
    // -------------------------------------------------------------------------
    function automatic logic [31:0] galois_step(input logic [31:0] s);
        logic [31:0] cur;
        cur = (s == 32'h0) ? 32'h2468_ACE1 : s;
        return {1'b0, cur[31:1]} ^ (cur[0] ? 32'h8020_0003 : 32'h0);
    endfunction

    function automatic logic [4:0] clz24_ref(input logic [23:0] v);
        for (int b = 23; b >= 0; b--) begin
            if (v[b]) return 5'(b);
        end
        return 5'd0;
    endfunction

    function automatic logic signed [7:0] clip_i8_sym(input int v);
        if (v > 127)  return 8'sd127;
        if (v < -127) return -8'sd127;
        return $signed(v[7:0]);
    endfunction

    function automatic logic signed [15:0] clip_i16_sym(input int v);
        if (v > 32767)  return 16'sd32767;
        if (v < -32767) return -16'sd32767;
        return $signed(v[15:0]);
    endfunction

    // 与 vector_round_shift 相同的向偶数舍入移位 (shift >= 0)
    function automatic longint signed rne_rshift64(input longint signed x, input int shift);
        longint signed shifted, rem, half;
        if (shift <= 0) return x <<< (-shift);
        if (shift >= 63) return 0;
        shifted = x >>> shift;
        half = 64'sd1 <<< (shift - 1);
        rem  = x & ((64'sd1 <<< shift) - 64'sd1);
        // 仅在 rem > half 或 (rem == half && shifted[0] == 1) 时向上舍入
        if (rem > half || (rem == half && shifted[0]))
            return shifted + 64'sd1;
        else
            return shifted;
    endfunction

    // 与 NPU 矩阵引擎一致的逐张量重定量 (q_mult = 2^30, q_shift = -5 -> 总右移 6)
    // 精确公式: round_rne(acc * q_mult / 2^(31 - q_shift))
    // 当 q_mult = 32'h4000_0000 (2^30), q_shift = -5 时: acc * 2^30 / 2^36 = acc / 64
    localparam logic signed [31:0] TEST_Q_MULT  = 32'h4000_0000;
    localparam logic signed [31:0] TEST_Q_SHIFT = -32'sd5; // total right shift = 31 - (-5) - 30 = 6 (除以64)

    function automatic logic signed [7:0] requant_gemm_ref(input longint signed acc);
        longint signed prod, q;
        prod = acc * longint'(TEST_Q_MULT);
        q = rne_rshift64(prod, 36);
        if (q > 127)  return 8'sd127;
        if (q < -128) return -8'sd128;
        return $signed(q[7:0]);
    endfunction

    // -------------------------------------------------------------------------
    // 任务封装: GEMM / ZO_EMA / ZO_UPD / ADD_S8
    // -------------------------------------------------------------------------
    task automatic run_hw_gemm(input bit perturb_en, input string tag);
        logic [1:0] err;
        axil_write(ADDR_LHS_BASE,   MEM_X_BASE);
        axil_write(ADDR_RHS_BASE,   MEM_W_BASE);
        axil_write(ADDR_DST_BASE,   MEM_Y_BASE);
        axil_write(ADDR_BIAS_BASE,  MEM_BIAS_BASE);
        axil_write(ADDR_K,          32'd16);
        axil_write(ADDR_N,          32'd16);
        axil_write(ADDR_M,          32'd16);
        axil_write(ADDR_LHS_STRIDE, 32'd16);
        axil_write(ADDR_RHS_STRIDE, 32'd16);
        axil_write(ADDR_DST_STRIDE, 32'd16);
        axil_write(ADDR_LHS_ZP,     32'd0);
        axil_write(ADDR_RHS_ZP,     32'd0);
        axil_write(ADDR_DST_ZP,     32'd0);
        axil_write(ADDR_Q_MULT,     TEST_Q_MULT);
        axil_write(ADDR_Q_SHIFT,    TEST_Q_SHIFT);
        axil_write(ADDR_ACT_MIN,    -32'sd128);
        axil_write(ADDR_ACT_MAX,    32'sd127);
        axil_write(ADDR_IA_REUSE,   32'd1);
        axil_write(ADDR_W_REUSE,    32'd1);
        axil_write(ADDR_DATAFLOW,   32'd0); // WS
        axil_write(ADDR_ROW_GROUPS, 32'd1);
        axil_write(ADDR_ROW_TAIL,   32'd1);
        axil_write(ADDR_COL_GROUPS, 32'd1);
        axil_write(ADDR_COL_TAIL,   32'd1);
        axil_write(ADDR_ZO_CTRL,    {29'd0, 2'b00, perturb_en});
        axil_write(ADDR_CTRL,       32'h0000_0001); // calc_start=1, vector_enable=0
        wait_npu_done(err, tag);
    endtask

    task automatic run_hw_gemm_ctrl(input logic [31:0] zo_ctrl, input string tag);
        logic [1:0] err;
        axil_write(ADDR_LHS_BASE,   MEM_X_BASE);
        axil_write(ADDR_RHS_BASE,   MEM_W_BASE);
        axil_write(ADDR_DST_BASE,   MEM_Y_BASE);
        axil_write(ADDR_BIAS_BASE,  MEM_BIAS_BASE);
        axil_write(ADDR_K,          32'd16);
        axil_write(ADDR_N,          32'd16);
        axil_write(ADDR_M,          32'd16);
        axil_write(ADDR_LHS_STRIDE, 32'd16);
        axil_write(ADDR_RHS_STRIDE, 32'd16);
        axil_write(ADDR_DST_STRIDE, 32'd16);
        axil_write(ADDR_LHS_ZP,     32'd0);
        axil_write(ADDR_RHS_ZP,     32'd0);
        axil_write(ADDR_DST_ZP,     32'd0);
        axil_write(ADDR_Q_MULT,     TEST_Q_MULT);
        axil_write(ADDR_Q_SHIFT,    TEST_Q_SHIFT);
        axil_write(ADDR_ACT_MIN,    -32'sd128);
        axil_write(ADDR_ACT_MAX,    32'sd127);
        axil_write(ADDR_IA_REUSE,   32'd1);
        axil_write(ADDR_W_REUSE,    32'd1);
        axil_write(ADDR_DATAFLOW,   32'd0); // WS
        axil_write(ADDR_ROW_GROUPS, 32'd1);
        axil_write(ADDR_ROW_TAIL,   32'd1);
        axil_write(ADDR_COL_GROUPS, 32'd1);
        axil_write(ADDR_COL_TAIL,   32'd1);
        axil_write(ADDR_ZO_CTRL,    zo_ctrl);
        axil_write(ADDR_CTRL,       32'h0000_0001); // calc_start=1, vector_enable=0
        wait_npu_done(err, tag);
    endtask

    task automatic load_zo_seed(input logic [31:0] seed);
        axil_write(ADDR_ZO_SEED, seed);
        axil_write(ADDR_ZO_CTRL, 32'h0000_0008); // seed_load_pulse=1
    endtask

    task automatic run_hw_zo_ema(input logic signed [7:0] diff_i8, input string tag);
        logic [1:0] err;
        axil_write(ADDR_LHS_BASE,   MEM_M_BASE);
        axil_write(ADDR_DST_BASE,   MEM_M_BASE); // 原地更新 m
        axil_write(ADDR_VECTOR_OP,  32'd9);      // ADD_S8 占位
        axil_write(ADDR_VECTOR_LEN, 32'd256);
        axil_write(ADDR_ZO_SCALAR,  {24'd0, diff_i8});
        axil_write(ADDR_ZO_CTRL,    {29'd0, 2'b01, 1'b0}); // vpu_zo_mode=01 (ZO_EMA)
        axil_write(ADDR_CTRL,       32'h0000_0101); // cfg_vector_enable=1, calc_start=1
        wait_npu_done(err, tag);
    endtask

    task automatic run_hw_zo_upd(input logic signed [15:0] neg_lr_q8, input string tag);
        logic [1:0] err;
        axil_write(ADDR_LHS_BASE,   MEM_M_BASE);
        axil_write(ADDR_RHS_BASE,   MEM_W_BASE);
        axil_write(ADDR_DST_BASE,   MEM_W_BASE); // 原地更新 W_q
        axil_write(ADDR_VECTOR_OP,  32'd9);
        axil_write(ADDR_VECTOR_LEN, 32'd256);
        axil_write(ADDR_ACT_MIN,    -32'sd127);
        axil_write(ADDR_ACT_MAX,    32'sd127);
        axil_write(ADDR_ZO_SCALAR,  {8'd0, neg_lr_q8, 8'd0});
        axil_write(ADDR_ZO_CTRL,    {29'd0, 2'b10, 1'b0}); // vpu_zo_mode=10 (ZO_UPD)
        axil_write(ADDR_CTRL,       32'h0000_0101); // cfg_vector_enable=1, calc_start=1
        wait_npu_done(err, tag);
    endtask

    // -------------------------------------------------------------------------
    // 主测试流程
    // -------------------------------------------------------------------------
    logic signed [7:0]  X_mat   [16][16];
    logic signed [7:0]  W_star  [16][16];
    logic signed [7:0]  W_cur   [16][16];
    logic signed [15:0] M_cur   [256];
    logic signed [7:0]  Y_tgt   [16][16];

    task automatic run_all_tests();
        logic [31:0] rd_val, lfsr_ref, seed_dir[4];
        logic [1:0]  err;
        int mismatches;
        int loss_init, loss_final, loss_clean;
        int loss_dir[4];
        logic signed [7:0] diff_i8[4];
        logic [31:0] l1_acc_ref;
        logic [4:0]  clz_k_ref;
        logic signed [15:0] neg_lr_q8;

        // 复位
        for (int i = 0; i < WORDS; i++) u_mem.mem[i] = 32'h0;
        rst_n = 1'b0;
        repeat (10) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);
        // 配置共享 SRAM IA Bank 数为 2 (>=2 满足非 compact 模式容量约束)
        axil_write(16'h0108, 32'd2);

        $display("======================================================================");
        $display(" LCV-QZO-Int NPU System-Level Verification (npu_axil_top + AXI Mem)   ");
        $display("======================================================================");

        // 初始化确定性输入矩阵 X, 目标权重 W_star, 初始权重 W_cur, 偏置 0
        for (int r = 0; r < 16; r++) begin
            mem_write_i32(MEM_BIAS_BASE + r * 4, 32'sd0);
            for (int c = 0; c < 16; c++) begin
                // X in [-24, 24], 满秩且数值适中避免重定量饱和
                X_mat[r][c]  = $signed(8'((((r * 7 + c * 11 + 3) % 33) - 16)));
                W_star[r][c] = $signed(8'((((r * 5 + c * 3  + 1) % 21) - 10)));
                // 初始权重与目标有明显偏差
                W_cur[r][c]  = clip_i8_sym(int'(W_star[r][c]) + (((r + c) % 2 == 0) ? 14 : -14));
                mem_write_i8(MEM_X_BASE + r * 16 + c, X_mat[r][c]);
                mem_write_i8(MEM_W_BASE + r * 16 + c, W_cur[r][c]);
                M_cur[r * 16 + c] = 16'sd0;
                mem_write_i16(MEM_M_BASE + (r * 16 + c) * 2, 16'sd0);
            end
        end

        // 计算目标输出 Y_tgt = requant(X * W_star)
        for (int r = 0; r < 16; r++) begin
            for (int c = 0; c < 16; c++) begin
                longint signed acc;
                acc = 0;
                for (int k = 0; k < 16; k++)
                    acc += longint'(X_mat[r][k]) * longint'(W_star[c][k]);
                Y_tgt[r][c] = requant_gemm_ref(acc);
            end
        end

        // =====================================================================
        // TEST 1A: 正常推理零回归 (16x16 INT8 GEMM, zo_perturb_en=0)
        // =====================================================================
        run_hw_gemm(1'b0, "TEST1A_NORMAL_GEMM");
        mismatches = 0;
        loss_init  = 0;
        for (int r = 0; r < 16; r++) begin
            for (int c = 0; c < 16; c++) begin
                longint signed acc;
                logic signed [7:0] ref_y, hw_y;
                int d;
                acc = 0;
                for (int k = 0; k < 16; k++)
                    acc += longint'(X_mat[r][k]) * longint'(W_cur[c][k]);
                ref_y = requant_gemm_ref(acc);
                hw_y  = mem_read_i8(MEM_Y_BASE + r * 16 + c);
                if (hw_y !== ref_y) begin
                    if (mismatches < 8)
                        $display("  [FAIL] GEMM (%0d,%0d): hw=%0d ref=%0d", r, c, hw_y, ref_y);
                    mismatches++;
                end
                d = int'(hw_y) - int'(Y_tgt[r][c]);
                loss_init += (d < 0) ? -d : d;
            end
        end
        if (mismatches != 0) $fatal(1, "[TEST 1A FAIL] Normal GEMM mismatches=%0d", mismatches);
        $display("[PASS] TEST 1A: Normal 16x16 INT8 GEMM zero-regression (0/256 mismatches, init_loss=%0d)", loss_init);

        // =====================================================================
        // TEST 1B: 正常 VPU ADD_S8 零回归 (vpu_zo_mode=00)
        // =====================================================================
        for (int i = 0; i < 32; i++) begin
            mem_write_i8(MEM_VPU_A_BASE + i, $signed(8'((i * 3) - 40)));
            mem_write_i8(MEM_VPU_B_BASE + i, $signed(8'(20 - i)));
        end
        axil_write(ADDR_LHS_BASE,     MEM_VPU_A_BASE);
        axil_write(ADDR_RHS_BASE,     MEM_VPU_B_BASE);
        axil_write(ADDR_DST_BASE,     MEM_VPU_O_BASE);
        axil_write(ADDR_VECTOR_OP,    32'd9); // ADD_S8
        axil_write(ADDR_VECTOR_LEN,   32'd32);
        axil_write(ADDR_DST_ZP,       32'd0);
        axil_write(ADDR_ACT_MIN,      -32'sd128);
        axil_write(ADDR_ACT_MAX,      32'sd127);
        axil_write(ADDR_LHS_ZP,       32'd0);
        axil_write(ADDR_RHS_ZP,       32'd0);
        axil_write(ADDR_ADD_IN1_MULT, 32'h4000_0000); // 2^30
        axil_write(ADDR_ADD_IN1_SHF,  32'sd0);
        axil_write(ADDR_ADD_IN2_MULT, 32'h4000_0000);
        axil_write(ADDR_ADD_IN2_SHF,  32'sd0);
        axil_write(ADDR_ADD_LSHIFT,   32'd1);
        axil_write(ADDR_Q_MULT,       32'h4000_0000);
        axil_write(ADDR_Q_SHIFT,      32'sd0);
        axil_write(ADDR_ZO_CTRL,      32'h0000_0000); // vpu_zo_mode=00
        axil_write(ADDR_CTRL,         32'h0000_0101);
        wait_npu_done(err, "TEST1B_VPU_ADD_S8");
        mismatches = 0;
        for (int i = 0; i < 32; i++) begin
            int a, b;
            longint signed s1, s2, o;
            logic signed [7:0] hw_o;
            a = int'($signed(8'((i * 3) - 40)));
            b = int'($signed(8'(20 - i)));
            s1 = rne_rshift64(longint'(a << 1) * 64'h4000_0000, 31);
            s2 = rne_rshift64(longint'(b << 1) * 64'h4000_0000, 31);
            o  = rne_rshift64((s1 + s2) * 64'h4000_0000, 31);
            hw_o = mem_read_i8(MEM_VPU_O_BASE + i);
            if (hw_o !== $signed(o[7:0])) begin
                if (mismatches < 8)
                    $display("  [FAIL] ADD_S8 [%0d]: hw=%0d ref=%0d", i, hw_o, o);
                mismatches++;
            end
        end
        if (mismatches != 0) $fatal(1, "[TEST 1B FAIL] VPU ADD_S8 mismatches=%0d", mismatches);
        $display("[PASS] TEST 1B: Normal VPU ADD_S8 zero-regression (0/32 mismatches)");

        // =====================================================================
        // TEST 1C: 批量多行 Softmax (rows=4, depth=5) 与单行 Softmax 逐比特一致性
        // =====================================================================
        begin
            localparam logic [31:0] MEM_SM_IN    = 32'h0000_9000;
            localparam logic [31:0] MEM_SM_LUT   = 32'h0000_9400;
            localparam logic [31:0] MEM_SM_REF   = 32'h0000_9C00;
            localparam logic [31:0] MEM_SM_BATCH = 32'h0000_A000;
            for (int d = 0; d < 256; d++) begin
                // 单调递减 Q31 exp LUT 测试表
                mem_write_i32(MEM_SM_LUT + d * 4, (d < 32) ? (32'h7fff_ffff >> (d / 4)) : 32'd0);
            end
            for (int r = 0; r < 4; r++) begin
                for (int c = 0; c < 5; c++) begin
                    mem_write_i8(MEM_SM_IN + r * 5 + c, $signed(8'((r * 7 + c * 5 - 12))));
                end
            end
            // 逐行调用 (兼容旧编码 length[31:16]=0)
            for (int r = 0; r < 4; r++) begin
                axil_write(ADDR_LHS_BASE,   MEM_SM_IN + r * 5);
                axil_write(ADDR_RHS_BASE,   MEM_SM_LUT);
                axil_write(ADDR_DST_BASE,   MEM_SM_REF + r * 5);
                axil_write(ADDR_VECTOR_OP,  32'd10); // SOFTMAX_S8
                axil_write(ADDR_VECTOR_LEN, 32'd5);
                axil_write(ADDR_ZO_CTRL,    32'h0000_0000);
                axil_write(ADDR_CTRL,       32'h0000_0101);
                wait_npu_done(err, "TEST1C_SOFTMAX_SINGLE");
            end
            // 单次批量调用 (rows=4 编码于 length[31:16], depth=5 编码于 length[15:0])
            axil_write(ADDR_LHS_BASE,   MEM_SM_IN);
            axil_write(ADDR_RHS_BASE,   MEM_SM_LUT);
            axil_write(ADDR_DST_BASE,   MEM_SM_BATCH);
            axil_write(ADDR_VECTOR_OP,  32'd10); // SOFTMAX_S8
            axil_write(ADDR_VECTOR_LEN, (32'd4 << 16) | 32'd5);
            axil_write(ADDR_ZO_CTRL,    32'h0000_0000);
            axil_write(ADDR_CTRL,       32'h0000_0101);
            wait_npu_done(err, "TEST1C_SOFTMAX_BATCH");
            mismatches = 0;
            for (int i = 0; i < 20; i++) begin
                logic signed [7:0] ref_s, bat_s;
                ref_s = mem_read_i8(MEM_SM_REF + i);
                bat_s = mem_read_i8(MEM_SM_BATCH + i);
                if (bat_s !== ref_s) begin
                    if (mismatches < 8)
                        $display("  [FAIL] BATCH_SOFTMAX [%0d]: batch=%0d ref=%0d", i, bat_s, ref_s);
                    mismatches++;
                end
            end
            if (mismatches != 0) $fatal(1, "[TEST 1C FAIL] Batched Softmax mismatches=%0d", mismatches);
            $display("[PASS] TEST 1C: Batched Multi-Row Softmax (4x5) bit-exact vs single-row (0/20 mismatches)");
        end

        // =====================================================================
        // TEST 2: DfT / LBIST 共享 LFSR 隔离与全零种子保护
        // =====================================================================
        load_zo_seed(32'h0000_0000);
        repeat (2) @(posedge clk);
        if (zo_lfsr_state !== 32'h2468_ACE1)
            $fatal(1, "[TEST 2 FAIL] Zero-seed guard failed: got 0x%08x", zo_lfsr_state);

        load_zo_seed(32'h1357_9BDF);
        repeat (2) @(posedge clk);
        if (zo_lfsr_state !== 32'h1357_9BDF)
            $fatal(1, "[TEST 2 FAIL] Seed load failed: got 0x%08x", zo_lfsr_state);

        lfsr_ref = 32'h1357_9BDF;
        @(negedge clk);
        lbist_en = 1'b1;
        for (int cyc = 0; cyc < 10; cyc++) begin
            @(posedge clk);
            #1;
            lfsr_ref = galois_step(lfsr_ref);
            if (zo_lfsr_state !== lfsr_ref)
                $fatal(1, "[TEST 2 FAIL] LBIST step %0d: hw=0x%08x ref=0x%08x", cyc, zo_lfsr_state, lfsr_ref);
        end
        @(negedge clk);
        lbist_en = 1'b0;
        repeat (2) @(posedge clk);
        $display("[PASS] TEST 2 : DfT/LBIST shared LFSR isolation & zero-seed guard (10/10 cycles exact)");

        // =====================================================================
        // TEST 3: 完整多步 LCV-QZO-Int 片上学习闭环 (8 steps x 4 directions)
        // =====================================================================
        neg_lr_q8 = -16'sd1024; // -4.0 in Q8 (经 2^(k+8) L1归一化后每步更新 ~1-2 LSB)
        $display("----------------------------------------------------------------------");
        $display(" Step | Clean Loss | diff_i8[0..3]       | clz_k | l1_acc[31:5] | Match");
        $display("----------------------------------------------------------------------");

        for (int step = 0; step < 8; step++) begin
            // 0) 测量当前干净权重 Loss
            run_hw_gemm(1'b0, $sformatf("STEP%0d_CLEAN", step));
            loss_clean = 0;
            for (int r = 0; r < 16; r++) begin
                for (int c = 0; c < 16; c++) begin
                    int d = int'(mem_read_i8(MEM_Y_BASE + r * 16 + c)) - int'(Y_tgt[r][c]);
                    loss_clean += (d < 0) ? -d : d;
                end
            end

            // 1) Phase 0: 4 个方向的在飞 ±1 扰动前向推理 + 0-LSB 对拍
            for (int dir = 0; dir < 4; dir++) begin
                logic [31:0] s_ref;
                seed_dir[dir] = 32'hA5A5_1001 ^ (step * 32'h0101_0013) ^ (dir * 32'h1357_2469);
                load_zo_seed(seed_dir[dir]);
                run_hw_gemm(1'b1, $sformatf("STEP%0d_P0_DIR%0d", step, dir));

                // 黄金对拍 Phase 0 (每 16 元素行步进一次 LFSR)
                s_ref = (seed_dir[dir] == 32'h0) ? 32'h2468_ACE1 : seed_dir[dir];
                begin
                    logic signed [7:0] W_p[16][16];
                    for (int r = 0; r < 16; r++) begin
                        for (int c = 0; c < 16; c++) begin
                            int delta = s_ref[c] ? 1 : -1;
                            W_p[r][c] = clip_i8_sym(int'(W_cur[r][c]) + delta);
                        end
                        s_ref = galois_step(s_ref);
                    end
                    loss_dir[dir] = 0;
                    mismatches = 0;
                    for (int r = 0; r < 16; r++) begin
                        for (int c = 0; c < 16; c++) begin
                            longint signed acc;
                            logic signed [7:0] ref_y, hw_y;
                            int d;
                            acc = 0;
                for (int k = 0; k < 16; k++)
                                acc += longint'(X_mat[r][k]) * longint'(W_p[c][k]);
                            ref_y = requant_gemm_ref(acc);
                            hw_y  = mem_read_i8(MEM_Y_BASE + r * 16 + c);
                            if (hw_y !== ref_y) begin
                                if (mismatches < 4)
                                    $display("  [FAIL] P0 step=%0d dir=%0d (%0d,%0d): hw=%0d ref=%0d",
                                             step, dir, r, c, hw_y, ref_y);
                                mismatches++;
                            end
                            d = int'(hw_y) - int'(Y_tgt[r][c]);
                            loss_dir[dir] += (d < 0) ? -d : d;
                        end
                    end
                    if (mismatches != 0)
                        $fatal(1, "[TEST 3 FAIL] Phase 0 mismatch step=%0d dir=%0d count=%0d", step, dir, mismatches);
                end
            end

            // 2) Phase 0.5: Host LOO-CV 优势计算与对称 INT8 重缩放
            begin
                int sum_l = loss_dir[0] + loss_dir[1] + loss_dir[2] + loss_dir[3];
                int adv[4];
                int max_abs = 1;
                for (int dir = 0; dir < 4; dir++) begin
                    // adv_i = 3 * L_i - (sum_l - L_i) = 4 * L_i - sum_l (精确整数比例)
                    adv[dir] = 4 * loss_dir[dir] - sum_l;
                    if (adv[dir] > max_abs)  max_abs = adv[dir];
                    if (-adv[dir] > max_abs) max_abs = -adv[dir];
                end
                for (int dir = 0; dir < 4; dir++) begin
                    int scaled = (adv[dir] * 127) / max_abs;
                    diff_i8[dir] = clip_i8_sym(scaled);
                end
            end

            // 3) Phase 1: 4 个方向依次重放相同种子执行硬件 ZO_EMA + 0-LSB 对拍
            for (int dir = 0; dir < 4; dir++) begin
                logic [31:0] s_ref;
                load_zo_seed(seed_dir[dir]);
                run_hw_zo_ema(diff_i8[dir], $sformatf("STEP%0d_P1_DIR%0d", step, dir));

                // 黄金对拍 Phase 1
                s_ref = (seed_dir[dir] == 32'h0) ? 32'h2468_ACE1 : seed_dir[dir];
                l1_acc_ref = 32'd0;
                mismatches = 0;
                for (int tile = 0; tile < 16; tile++) begin
                    for (int lane = 0; lane < 16; lane++) begin
                        int idx = tile * 16 + lane;
                        int m_old = int'(M_cur[idx]);
                        int m_dec = m_old - (m_old >>> 3);
                        int delta = s_ref[lane] ? int'(diff_i8[dir]) : -int'(diff_i8[dir]);
                        logic signed [15:0] m_new = clip_i16_sym(m_dec + delta);
                        int abs_m = (m_new < 0) ? -int'(m_new) : int'(m_new);
                        logic signed [15:0] hw_m = mem_read_i16(MEM_M_BASE + idx * 2);
                        M_cur[idx] = m_new;
                        l1_acc_ref = l1_acc_ref + 32'(abs_m);
                        if (hw_m !== m_new) begin
                            if (mismatches < 4)
                                $display("  [FAIL] P1 step=%0d dir=%0d idx=%0d: hw=%0d ref=%0d",
                                         step, dir, idx, hw_m, m_new);
                            mismatches++;
                        end
                    end
                    s_ref = galois_step(s_ref);
                end
                clz_k_ref = clz24_ref(l1_acc_ref[29:6]);
                axil_read(ADDR_ZO_CLZ_STAT, rd_val);
                if (mismatches != 0)
                    $fatal(1, "[TEST 3 FAIL] Phase 1 m mismatch step=%0d dir=%0d count=%0d", step, dir, mismatches);
                if (rd_val[4:0] !== clz_k_ref || rd_val[31:5] !== l1_acc_ref[31:5])
                    $fatal(1, "[TEST 3 FAIL] Phase 1 CLZ_STAT mismatch step=%0d dir=%0d: hw(k=%0d,acc=%0d) ref(k=%0d,acc=%0d)",
                           step, dir, rd_val[4:0], rd_val[31:5], clz_k_ref, l1_acc_ref[31:5]);
            end

            // 4) Phase 2: 硬件 ZO_UPD 复用 VPU 标量乘法器与移位舍入单元原地更新 W_q
            run_hw_zo_upd(neg_lr_q8, $sformatf("STEP%0d_P2", step));
            mismatches = 0;
            for (int r = 0; r < 16; r++) begin
                for (int c = 0; c < 16; c++) begin
                    int idx = r * 16 + c;
                    longint signed prod = longint'(M_cur[idx]) * longint'(neg_lr_q8);
                    longint signed upd  = rne_rshift64(prod, int'(clz_k_ref) + 8);
                    logic signed [7:0] w_new = clip_i8_sym(int'(W_cur[r][c]) + int'(upd));
                    logic signed [7:0] hw_w  = mem_read_i8(MEM_W_BASE + idx);
                    W_cur[r][c] = w_new;
                    if (hw_w !== w_new) begin
                        if (mismatches < 4)
                            $display("  [FAIL] P2 step=%0d idx=%0d: hw=%0d ref=%0d (m=%0d k=%0d upd=%0d)",
                                     step, idx, hw_w, w_new, M_cur[idx], clz_k_ref, upd);
                        mismatches++;
                    end
                end
            end
            if (mismatches != 0)
                $fatal(1, "[TEST 3 FAIL] Phase 2 W_q mismatch step=%0d count=%0d", step, mismatches);

            $display("  %2d  | %10d | %4d,%4d,%4d,%4d |   %2d  | %12d | 0-LSB",
                     step, loss_clean, diff_i8[0], diff_i8[1], diff_i8[2], diff_i8[3],
                     clz_k_ref, l1_acc_ref[31:5]);
        end

        // 最终干净权重 Loss 评估
        run_hw_gemm(1'b0, "FINAL_CLEAN_GEMM");
        loss_final = 0;
        for (int r = 0; r < 16; r++) begin
            for (int c = 0; c < 16; c++) begin
                int d = int'(mem_read_i8(MEM_Y_BASE + r * 16 + c)) - int'(Y_tgt[r][c]);
                loss_final += (d < 0) ? -d : d;
            end
        end
        $display("----------------------------------------------------------------------");
        $display("[PASS] TEST 3 : LCV-QZO-Int 8-step closed-loop training complete!");
        $display("       Clean Loss: %0d -> %0d (reduction: %0d, %.1f%%)",
                 loss_init, loss_final, loss_init - loss_final,
                 100.0 * real'(loss_init - loss_final) / real'(loss_init));
        if (loss_final >= loss_init)
            $fatal(1, "[TEST 3 FAIL] Expected loss_final (%0d) < loss_init (%0d)", loss_final, loss_init);

        // =====================================================================
        // TEST 4: ORCA-QZO v3.2 (SC-BCGE+) REG_ZO_CTRL[23:22] R/W,
        //         single-column perturbation, mu=4/2, [-127,127] reflection,
        //         and v2.0 backward compatibility
        // =====================================================================
        $display("[TEST 4] ORCA-QZO v3.2 SC-BCGE+ register, reflection & v2.0 compat...");
        begin
            logic [31:0] v32_rd;
            logic [31:0] v32_seed;
            logic signed [7:0] W_v32 [0:15][0:15];
            logic signed [7:0] W_pert [0:15][0:15];
            logic signed [7:0] Y_ref_v32 [0:15][0:15];
            int target_col;

            // 4A) REG_ZO_CTRL[23:22] full-word & wr_strb[2] byte-enable R/W
            axil_write(ADDR_ZO_CTRL, 32'h00C5_0011); // mu_sel=1, coord_en=1, h_idx=5, rwh=1, perturb=1
            axil_read(ADDR_ZO_CTRL, v32_rd);
            if (v32_rd[23:16] !== 8'hC5 || v32_rd[4] !== 1'b1 || v32_rd[0] !== 1'b1)
                $fatal(1, "[TEST 4 FAIL] Full-word REG_ZO_CTRL R/W mismatch: got=0x%08x", v32_rd);

            // Byte-2 only write: clear mu_sel (bit 23), keep coord_en=1 (bit 22), h_idx=3; lower bytes unchanged
            axil_write_strb(ADDR_ZO_CTRL, 32'h0043_FFFF, 4'b0100);
            axil_read(ADDR_ZO_CTRL, v32_rd);
            if (v32_rd[23:16] !== 8'h43 || v32_rd[7:0] !== 8'h11)
                $fatal(1, "[TEST 4 FAIL] Byte-enable wr_strb[2] REG_ZO_CTRL mismatch: got=0x%08x", v32_rd);

            // Prepare weights with boundary reflection cases in target_col = 5
            target_col = 5;
            for (int r = 0; r < 16; r++) begin
                for (int c = 0; c < 16; c++) begin
                    logic signed [7:0] wv;
                    if (c == target_col) begin
                        case (r)
                            0:       wv =  8'sd127; // +4 -> reflect 123; +2 -> reflect 125
                            1:       wv =  8'sd125; // +4 -> reflect 121; +2 -> 127
                            2:       wv = -8'sd127; // -4 -> reflect -123; -2 -> reflect -125
                            3:       wv = -8'sd125; // -4 -> reflect -121; -2 -> -127
                            4:       wv =  8'sd124; // +4 -> reflect 120; +2 -> 126
                            5:       wv = -8'sd124; // -4 -> reflect -120; -2 -> -126
                            default: wv =  8'sd20 - 8'(r * 3);
                        endcase
                    end else begin
                        wv = 8'sd15 - 8'(((r * 5 + c * 3) % 31));
                    end
                    W_v32[r][c] = wv;
                    mem_write_i8(MEM_W_BASE + r * 16 + c, wv);
                end
            end

            // 4B) Single-column perturbation with mu=4 (mu_sel=0) & mu=2 (mu_sel=1), RWH masked
            v32_seed = 32'hA5A5_5A5A;
            for (int mu_sel = 0; mu_sel < 2; mu_sel++) begin
                int mu_val = mu_sel ? 2 : 4;
                logic [31:0] s_ref = v32_seed;
                logic [31:0] ctrl_word = (32'(mu_sel) << 23) | (32'd1 << 22) |
                                         (32'(target_col) << 16) | (32'd15 << 12) |
                                         (32'd1 << 4) | 32'd1;
                load_zo_seed(v32_seed);
                run_hw_gemm_ctrl(ctrl_word, mu_sel ? "TEST4_COORD_MU2" : "TEST4_COORD_MU4");

                for (int r = 0; r < 16; r++) begin
                    for (int c = 0; c < 16; c++) begin
                        int w_i = int'(W_v32[r][c]);
                        if (r < 15 && c == target_col) begin
                            int add_v = w_i + mu_val;
                            int sub_v = w_i - mu_val;
                            bit eff_plus = s_ref[c] ? !(add_v > 127) : (sub_v < -127);
                            W_pert[r][c] = eff_plus ? 8'(add_v) : 8'(sub_v);
                        end else begin
                            W_pert[r][c] = W_v32[r][c];
                        end
                    end
                    s_ref = galois_step(s_ref);
                end
                for (int r = 0; r < 16; r++) begin
                    for (int c = 0; c < 16; c++) begin
                        longint signed acc = 0;
                        for (int n = 0; n < 16; n++)
                            acc += longint'(X_mat[r][n]) * longint'(W_pert[c][n]);
                        Y_ref_v32[r][c] = requant_gemm_ref(acc);
                    end
                end
                mismatches = 0;
                for (int r = 0; r < 16; r++) begin
                    for (int c = 0; c < 16; c++) begin
                        logic signed [7:0] hw_y = mem_read_i8(MEM_Y_BASE + r * 16 + c);
                        if (hw_y !== Y_ref_v32[r][c]) mismatches++;
                    end
                end
                if (mismatches != 0)
                    $fatal(1, "[TEST 4 FAIL] SC-BCGE+ mu=%0d mismatch count=%0d", mu_val, mismatches);
            end

            // 4C) v2.0 backward compatibility (REG_ZO_CTRL[22] == 0)
            begin
                logic [31:0] s_ref = v32_seed;
                load_zo_seed(v32_seed);
                run_hw_gemm_ctrl(32'h0000_0001, "TEST4_V2_COMPAT");
                for (int r = 0; r < 16; r++) begin
                    for (int c = 0; c < 16; c++) begin
                        int w_i = int'(W_v32[r][c]);
                        int step_v = w_i + (s_ref[c] ? 1 : -1);
                        if (step_v > 127) step_v = 127;
                        if (step_v < -127) step_v = -127;
                        W_pert[r][c] = 8'(step_v);
                    end
                    s_ref = galois_step(s_ref);
                end
                for (int r = 0; r < 16; r++) begin
                    for (int c = 0; c < 16; c++) begin
                        longint signed acc = 0;
                        for (int n = 0; n < 16; n++)
                            acc += longint'(X_mat[r][n]) * longint'(W_pert[c][n]);
                        Y_ref_v32[r][c] = requant_gemm_ref(acc);
                    end
                end
                mismatches = 0;
                for (int r = 0; r < 16; r++) begin
                    for (int c = 0; c < 16; c++) begin
                        logic signed [7:0] hw_y = mem_read_i8(MEM_Y_BASE + r * 16 + c);
                        if (hw_y !== Y_ref_v32[r][c]) mismatches++;
                    end
                end
                if (mismatches != 0)
                    $fatal(1, "[TEST 4 FAIL] v2.0 backward compat mismatch count=%0d", mismatches);
            end
            axil_write(ADDR_ZO_CTRL, 32'h0000_0000);
            $display("[PASS] TEST 4 : ORCA-QZO v3.2 SC-BCGE+ (mu=4/2, reflection, v2.0 compat) 0-LSB!");
        end

        $display("======================================================================");
        $display(" ALL SYSTEM-LEVEL TESTS PASSED WITH 0-LSB MISMATCHES!                 ");
        $display("======================================================================");
        $finish;
    endtask
    initial run_all_tests();
endmodule
