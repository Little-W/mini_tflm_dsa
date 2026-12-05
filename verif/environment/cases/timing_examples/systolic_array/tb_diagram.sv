module tb_diagram;
  logic clk=0, rst_n=0, weight_commit=0, store_weight_req=0;
  always #5 clk=~clk;
  logic signed [15:0] weight_in[4], data_in[4];
  logic signed [31:0] sum_in[4];
  wire signed [31:0] sum_out[4];
  wire [3:0] loads, commits;
  wire signed [15:0] active[4][4], prefetch[4][4], data[4][4];
  ws_systolic_array #(.SIZE(4), .p_exchange_weights(0)) dut(.*);
  for (genvar r=0;r<4;r++) begin:g_tap
    assign loads[r]=dut.gen_row[r].row_load_enable;
    assign commits[r]=dut.gen_row[r].row_commit_weight;
    for(genvar c=0;c<4;c++) begin:g_column
      assign active[r][c]=dut.gen_row[r].gen_col[c].ws_cell.weight_active;
      assign prefetch[r][c]=dut.gen_row[r].gen_col[c].ws_cell.weight_prefetch;
      assign data[r][c]=dut.data_pipe[r][c];
    end
  end
  task automatic tick;
    @(posedge clk); #1; @(negedge clk);
  endtask
  initial begin
    foreach(weight_in[c]) begin weight_in[c]=0;data_in[c]=0;sum_in[c]=0;end
    tick(); rst_n=1; store_weight_req=1;
    for(int r=3;r>=0;r--) begin
      foreach(weight_in[c]) weight_in[c]=16'(10*((r+c)%4)+c+1);
      tick();
    end
    for(int r=0;r<4;r++) for(int c=0;c<4;c++)
      assert(prefetch[r][c]==16'(10*((r+c)%4)+c+1)) else $fatal(1,"prefetch arrangement");
    $display("edge,load0,load1,load2,load3,commit0,commit1,commit2,commit3");
    for(int e=0;e<4;e++) begin
      weight_commit=(e==0);
      foreach(weight_in[c]) begin
        weight_in[c]=16'(1000+10*((3-e+c)%4)+c+1);
        data_in[c]=16'(c+1);sum_in[c]=5*c;
      end
      #1;
      for(int r=0;r<4;r++) begin
        assert(loads[r]==(r<=e)) else $fatal(1,"row load");
        assert(commits[r]==(r==e)) else $fatal(1,"row commit");
      end
      $display("E%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",e,
        loads[0],loads[1],loads[2],loads[3],commits[0],commits[1],commits[2],commits[3]);
      @(posedge clk); #1;
      for(int r=0;r<=e;r++) for(int c=0;c<4;c++)
        assert(active[r][c]==16'(10*((r+c)%4)+c+1)) else $fatal(1,"active weight");
      @(negedge clk);
    end
    for(int c=0;c<4;c++) assert(sum_out[c]==210+15*c) else $fatal(1,"matrix result");
    for(int r=0;r<4;r++) for(int c=0;c<4;c++) begin
      assert(prefetch[r][c]==16'(1000+10*((r+c)%4)+c+1)) else $fatal(1,"next weights");
      assert(data[r][c]==16'((r+c)%4+1)) else $fatal(1,"data routing");
    end
    $display("DIAGRAM_RTL_PASS");$finish;
  end
endmodule
