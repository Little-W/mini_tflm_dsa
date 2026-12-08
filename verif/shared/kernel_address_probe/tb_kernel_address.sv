`timescale 1ns/1ps
module address_case #(parameter int SIZE=16, W=(SIZE<=1)?1:$clog2(SIZE)) (output bit done);
    bit clk=0;
    always #1 clk=~clk;
    logic [W-1:0] read_col, output_col;
    logic [W-1:0] rows[SIZE], banks[SIZE];
    logic [W-1:0] ref_row[SIZE], ref_bank[SIZE], observed_row[SIZE], observed_bank[SIZE];
    kernel_address_candidate #(.SIZE(SIZE)) dut (.i_read_column(read_col),.i_output_column(output_col),
        .o_read_row(rows),.o_output_bank(banks));
    for (genvar c=0;c<SIZE;c++) begin : g_reference
        logic [W:0] row_ext, bank_ext;
        assign row_ext = read_col<=W'(c) ? (W+1)'(c)-{1'b0,read_col} :
            (W+1)'(c+SIZE)-{1'b0,read_col};
        assign bank_ext = {1'b0,output_col}+(W+1)'(c);
        assign ref_row[c]=row_ext[W-1:0];
        assign ref_bank[c]=bank_ext >= (W+1)'(SIZE) ? W'(bank_ext-(W+1)'(SIZE)) : W'(bank_ext);
        always @(posedge clk) begin
            observed_row[c] <= rows[c];
            observed_bank[c] <= banks[c];
            if (rows[c] !== ref_row[c] || banks[c] !== ref_bank[c])
                $fatal(1,"size %0d column %0d read %0d output %0d",SIZE,c,read_col,output_col);
        end
    end
    initial begin
        done=0; read_col=0; output_col=0;
        for(int a=0;a<(1<<W);a++) begin
            for(int b=0;b<(1<<W);b++) begin
                @(negedge clk); read_col=W'(a); output_col=W'(b);
                @(negedge clk);
                for(int c=0;c<SIZE;c++)
                    if(observed_row[c]!==ref_row[c] || observed_bank[c]!==ref_bank[c]) $fatal(1,"registered mismatch");
            end
        end
        done=1;
    end
endmodule
module tb_kernel_address;
    bit a,b,c;
    address_case #(.SIZE(16)) x(a);
    address_case #(.SIZE(5)) y(b);
    address_case #(.SIZE(4)) z(c);
    initial begin wait(a&&b&&c); $display("kernel address comparison passed"); $finish; end
endmodule
