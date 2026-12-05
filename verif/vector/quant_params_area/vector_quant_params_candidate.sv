// SPDX-License-Identifier: Apache-2.0
`default_nettype none

module vector_quant_params_candidate #(
    parameter int p_entries = 16,
    parameter int p_bus_width = 64,
    parameter int p_dma_index_width = $clog2(4*p_entries),
    parameter int p_read_index_width = $clog2(p_entries+1),
    parameter int p_active_width = $clog2(p_entries+1),
    parameter bit p_parallel_output = 1'b0
) (
    input wire logic clk,
    input wire logic i_wr_en,
    input wire logic i_wr_multiplier,
    input wire logic i_wr_shift,
    input wire logic [p_dma_index_width-1:0] i_wr_byte_index,
    input wire logic [p_bus_width-1:0] i_wr_data,
    input wire logic [p_active_width-1:0] i_active,
    input wire logic [p_read_index_width-1:0] i_rd_index,
    output logic signed [31:0] o_multiplier,
    output logic [5:0] o_right_shift,
    output logic signed [31:0] o_multiplier_vec[p_entries],
    output logic [5:0] o_right_shift_vec[p_entries]
);
    //! 0. Helper
    //! ---------

    localparam int p_banks = p_bus_width / 32;
    localparam int p_rows = (p_entries + p_banks - 1) / p_banks;
    localparam int p_row_width = (p_rows <= 1) ? 1 : $clog2(p_rows);
    localparam int p_word_index_width = p_dma_index_width + 1;
    logic [p_word_index_width-1:0] write_index [0:p_banks-1];
    logic [37:0] write_data [0:p_banks-1];
    logic [37:0] bank_read_data [0:p_banks-1];
    logic [37:0] bank_parallel_data [p_banks][p_rows];
    logic [37:0] read_data;

    //! 1. Input Decode
    //! ---------------

    for (genvar word_index = 0; word_index < p_banks; word_index++) begin : g_write_word
        logic [5:0] right_shift;
        assign write_index[word_index] = (p_word_index_width'(i_wr_byte_index) >> 2) +
            p_word_index_width'(word_index);
        assign right_shift = 6'd31 - i_wr_data[32*word_index +: 6];
        assign write_data[word_index] = {right_shift, i_wr_data[32*word_index +: 32]};
    end

    //! 2. Register Update
    //! ------------------

    for (genvar bank_index = 0; bank_index < p_banks; bank_index++) begin : g_bank
        logic wr_en;
        logic [p_row_width-1:0] wr_addr;
        logic [37:0] wr_data;

        // Preserve the original bank selection and write qualification.
        always_comb begin
            wr_en = 1'b0;
            wr_addr = '0;
            wr_data = '0;
            for (int word_index = 0; word_index < p_banks; word_index++) begin
                if ((write_index[word_index] % p_word_index_width'(p_banks)) == p_word_index_width'(bank_index)) begin
                    wr_en = i_wr_en && (i_wr_multiplier || i_wr_shift) &&
                        write_index[word_index] < p_word_index_width'(p_entries) &&
                        write_index[word_index] < p_word_index_width'(i_active);
                    wr_addr = p_row_width'(write_index[word_index] / p_banks);
                    wr_data = write_data[word_index];
                end
            end
        end

        if (p_parallel_output) begin : g_parallel
            logic [37:0] channel_data [p_rows];
            for (genvar row = 0; row < p_rows; row++) begin : g_row
                // Each fixed output has its own storage; masks update independently.
                always_ff @(posedge clk) begin
                    if (wr_en && (wr_addr == p_row_width'(row))) begin
                        if (i_wr_multiplier) begin
                            channel_data[row][31:0] <= wr_data[31:0];
                        end
                        if (i_wr_shift) begin
                            channel_data[row][37:32] <= wr_data[37:32];
                        end
                    end
                end
                assign bank_parallel_data[bank_index][row] = channel_data[row];
            end
            assign bank_read_data[bank_index] = channel_data[p_row_width'(i_rd_index / p_banks)];
        end else begin : g_single
            logic [0:0][37:0] rd_data;
            logic [0:0][p_row_width-1:0] rd_addr;
            assign rd_addr[0] = p_row_width'(i_rd_index / p_banks);
            assign bank_read_data[bank_index] = rd_data[0];
            for (genvar row = 0; row < p_rows; row++) begin : g_row
                assign bank_parallel_data[bank_index][row] = '0;
            end
            regfile #(
                .p_data_width(38), .p_depth(p_rows), .p_addr_width(p_row_width),
                .p_write_unit(1), .p_read_ports(1), .p_sync_read(1'b0)
            ) u_regfile (
                .clk(clk), .i_wr_en(wr_en), .i_wr_addr(wr_addr), .i_wr_data(wr_data),
                .i_wr_mask({{6{i_wr_shift}}, {32{i_wr_multiplier}}}),
                .i_rd_en(1'b1), .i_rd_addr(rd_addr), .o_rd_data(rd_data)
            );
        end
    end

    //! 3. Output Generation
    //! --------------------

    always_comb begin
        read_data = '0;
        for (int bank_index = 0; bank_index < p_banks; bank_index++) begin
            if ((i_rd_index % p_read_index_width'(p_banks)) == p_read_index_width'(bank_index) &&
                i_rd_index < p_read_index_width'(p_entries)) begin
                read_data = bank_read_data[bank_index];
            end
        end
    end
    assign o_multiplier = $signed(read_data[31:0]);
    assign o_right_shift = read_data[37:32];
    for (genvar lane = 0; lane < p_entries; lane++) begin : g_parallel_output
        assign o_multiplier_vec[lane] = $signed(bank_parallel_data[lane%p_banks][lane/p_banks][31:0]);
        assign o_right_shift_vec[lane] = bank_parallel_data[lane%p_banks][lane/p_banks][37:32];
    end
endmodule
`default_nettype wire
