`default_nettype none
module kernel_address_candidate #(
    parameter int SIZE = 16,
    localparam int INDEX_WIDTH = (SIZE <= 1) ? 1 : $clog2(SIZE)
) (
    input wire logic [INDEX_WIDTH-1:0] i_read_column,
    input wire logic [INDEX_WIDTH-1:0] i_output_column,
    output logic [INDEX_WIDTH-1:0] o_read_row [SIZE],
    output logic [INDEX_WIDTH-1:0] o_output_bank [SIZE]
);
    for (genvar column=0; column<SIZE; column++) begin : g_column
        if ((SIZE > 1) && ((SIZE & (SIZE-1)) == 0)) begin : g_power_of_two
            assign o_read_row[column] = INDEX_WIDTH'(column) - i_read_column;
            assign o_output_bank[column] = INDEX_WIDTH'(column) + i_output_column;
        end else begin : g_general
            logic [INDEX_WIDTH:0] read_row_ext, output_bank_ext;
            assign read_row_ext = (i_read_column <= INDEX_WIDTH'(column)) ?
                ((INDEX_WIDTH+1)'(column) - {1'b0,i_read_column}) :
                ((INDEX_WIDTH+1)'(column+SIZE) - {1'b0,i_read_column});
            assign output_bank_ext = {1'b0,i_output_column} + (INDEX_WIDTH+1)'(column);
            assign o_read_row[column] = read_row_ext[INDEX_WIDTH-1:0];
            assign o_output_bank[column] = output_bank_ext >= (INDEX_WIDTH+1)'(SIZE) ?
                INDEX_WIDTH'(output_bank_ext-(INDEX_WIDTH+1)'(SIZE)) : INDEX_WIDTH'(output_bank_ext);
        end
    end
endmodule
`default_nettype wire
