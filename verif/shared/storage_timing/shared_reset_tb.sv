// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module shared_reset_tb;
    logic clk = 0;
    logic sys_rst_n = 0, locked = 0;
    logic [2:0] reset_sync = 0;
    logic abort_reset = 0, abort_pending = 0;
    logic cfg_valid = 0;
    logic [2:0] cfg_banks = 2;
    logic [1:0] ia_rd = 0, ia_wr = 0;
    logic [3:0] ps_rd = 0, ps_wr = 0;
    logic [11:0] ia_ra [2], ia_wa [2], ps_ra [4], ps_wa [4];
    logic [127:0] ia_wd [2], ia_rdata [2], ps_wd [4], ps_rdata [4];
    logic [15:0] ia_mask [2];
    logic fault;
    logic [3:0] shared_access, fixed_read, fixed_write;
    wire core_rst_n = reset_sync[2] && !abort_reset;
    wire access_en = core_rst_n && !cfg_valid && !abort_pending;

    always #5 clk = ~clk;
    always_ff @(posedge clk) begin
        if (!sys_rst_n || !locked) reset_sync <= 0;
        else reset_sync <= {reset_sync[1:0], 1'b1};
    end

    ia_ps_channel_ram #(
        .p_bank_bytes(8192), .p_total_bytes(57344), .p_addr_width(12),
        .p_bank_count_width(3), .p_shared_write_stage(1'b1),
        .p_ia_nonempty_writes(1'b1), .p_paired_ia_ports(1'b1),
        .p_allow_inactive_return_updates(1'b1)
    ) dut (
        .clk(clk), .rst_n(core_rst_n), .i_access_enable(access_en),
        .i_cfg_valid(cfg_valid), .i_cfg_ia_banks(cfg_banks), .o_capacity_fault(fault),
        .i_ia_read_en(ia_rd), .i_ia_write_en(ia_wr),
        .i_ia_read_addr(ia_ra), .i_ia_write_addr(ia_wa), .o_ia_read_data(ia_rdata),
        .i_ia_write_data(ia_wd), .i_ia_shared_write_data(ia_wd[0]), .i_ia_write_mask(ia_mask),
        .i_ps_read_en(ps_rd), .i_ps_write_en(ps_wr),
        .i_ps_read_addr(ps_ra), .i_ps_write_addr(ps_wa),
        .o_ps_read_data(ps_rdata), .i_ps_write_data(ps_wd)
    );
    for (genvar channel = 0; channel < 4; channel++) begin : g_observe
        assign shared_access[channel] = dut.g_shared_bank[1].g_channel[channel].g_qualified_response.u_ram.i_access_enable;
        assign fixed_read[channel] = dut.g_fixed_channel[channel].ram_i_rd_en;
        assign fixed_write[channel] = dut.g_fixed_channel[channel].ram_i_wr_en;
    end

    task automatic configure;
        @(negedge clk); cfg_valid = 1;
        @(negedge clk); cfg_valid = 0;
    endtask
    task automatic expect_inhibited;
        #1;
        if (dut.ia_ram_i_wr_en || dut.ia_ram_i_rd_en || (|shared_access) ||
            (|fixed_read) || (|fixed_write))
            $fatal(1, "RAM access remained enabled during reset or abort");
    endtask
    initial begin
        for (int i = 0; i < 2; i++) begin
            ia_ra[i] = 0; ia_wa[i] = 0; ia_wd[i] = '1; ia_mask[i] = '1;
        end
        for (int i = 0; i < 4; i++) begin
            ps_ra[i] = 0; ps_wa[i] = 0; ps_wd[i] = '1;
        end
        repeat (2) @(negedge clk); sys_rst_n = 1; locked = 1;
        repeat (4) @(negedge clk);
        configure();
        @(negedge clk); ia_wr = 2'b01; ia_wa[0] = 12'd1;
        #1;
        if (!dut.g_shared_bank[1].g_channel[0].g_qualified_response.u_ram.i_a_write)
            $fatal(1, "Expected active shared-bank write");
        sys_rst_n = 0;
        #1;
        if (!core_rst_n) $fatal(1, "External reset asserted before sampled clock edge");
        if (!dut.g_shared_bank[1].g_channel[0].g_qualified_response.u_ram.i_a_write)
            $fatal(1, "Write unexpectedly inhibited before sampled reset edge");
        @(posedge clk); #1;
        expect_inhibited();
        if (dut.g_shared_bank[1].g_channel[0].g_qualified_response.u_ram.memory[0] !== 128'hffff_ffff_ffff_ffff_ffff_ffff_ffff_ffff)
            $fatal(1, "Expected write on the reset sampling edge");
        ps_ra[0] = 12'd9;
        #1;
        if (dut.g_shared_bank[1].g_channel[0].g_qualified_response.u_ram.i_a_addr != 7'd9)
            $fatal(1, "Expected address input to follow the selected source during reset");
        expect_inhibited();
        @(negedge clk); ia_wr = 0; ps_ra[0] = 0; sys_rst_n = 1;
        repeat (4) @(negedge clk); configure();
        @(negedge clk); ia_wr = 2'b01; ia_wa[0] = 12'd1;
        #1; locked = 0;
        #1; if (!core_rst_n) $fatal(1, "Lock loss asserted reset before sampled clock edge");
        @(posedge clk); #1; expect_inhibited();
        @(negedge clk); ia_wr = 0; locked = 1;
        repeat (4) @(negedge clk); configure();
        @(negedge clk); ia_wr = 2'b01; ia_wa[0] = 12'd1;
        #1; abort_pending = 1; expect_inhibited();
        @(posedge clk); #1; abort_reset = 1; expect_inhibited();
        @(negedge clk); ia_wr = 0; abort_reset = 0; abort_pending = 0;
        repeat (2) @(negedge clk); configure();
        @(negedge clk); ps_wr = 4'b0001; ps_wa[0] = 12'd0;
        #1; abort_pending = 1; expect_inhibited();
        $display("PASS: sampled external reset, sampled lock loss, abort inhibit and recovery");
        $finish;
    end
endmodule

`default_nettype wire
