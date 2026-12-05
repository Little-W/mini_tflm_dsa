`timescale 1ns/1ps
module tb_window_queue_fifo;
  localparam int LANES=2, WIDTH=2+4+16*LANES+LANES+2;
  logic clk=0,rst_n=0,configure=0,req_valid=0,req_ready;
  logic [31:0] req_p0=0,req_q0=0,req_cols=2;
  logic [1:0] req_tag=0;
  logic q_valid,q_ready,q_last,q_error,q_busy;
  logic [1:0] q_tag,q_mask;
  logic [3:0] q_col;
  logic signed [15:0] q_data[LANES];
  logic frontend_valid,frontend_active,frontend_ready,frontend_cols_valid;
  logic [31:0] frontend_p0,frontend_q0,frontend_cols;
  logic fe_valid,fe_ready,fe_last,fe_error,fe_busy=0,fe_beat=0,error_mode=0;
  logic [31:0] fe_position=0;
  logic [3:0] fe_col;
  logic [1:0] fe_mask;
  logic signed [15:0] fe_data[LANES];
  logic out_valid,out_ready=0,fifo_busy,out_last,out_error;
  logic [1:0] out_tag,out_mask;
  logic [3:0] out_col;
  logic [LANES-1:0][15:0] q_packed,out_packed;
  logic [WIDTH-1:0] fifo_input,fifo_output,stalled_payload;
  logic [31:0] rng=32'h752d09ab;
  int delivered=0,errors=0,accepted=0,launches=0;
  bit stalled=0;
  always #5 clk=~clk;

  conv_window_queue #(.DEPTH(4),.COL_W(4),.WINDOW_LANES(LANES),
      .p_max_cols(16),.p_frontend_outstanding(1)) queue (
    .clk(clk),.rst_n(rst_n),.configure(configure),.enable(1'b1),
    .req_valid(req_valid),.req_ready(req_ready),.req_p0(req_p0),.req_q0(req_q0),
    .req_cols(req_cols),.req_tag(req_tag),.rsp_valid(q_valid),.rsp_ready(q_ready),
    .rsp_tag(q_tag),.rsp_col(q_col),.rsp_data(q_data),.rsp_mask(q_mask),
    .rsp_last(q_last),.rsp_error(q_error),.busy(q_busy),.frontend_valid(frontend_valid),
    .frontend_active(frontend_active),.frontend_ready(frontend_ready),.frontend_p0(frontend_p0),
    .frontend_q0(frontend_q0),.frontend_cols(frontend_cols),.frontend_cols_valid(frontend_cols_valid),
    .frontend_rsp_valid(fe_valid),.frontend_rsp_ready(fe_ready),.frontend_rsp_col(fe_col),
    .frontend_rsp_data(fe_data),.frontend_rsp_mask(fe_mask),.frontend_rsp_last(fe_last),
    .frontend_error(fe_error)
  );
  for(genvar lane=0;lane<LANES;lane++) begin : g_pack
    assign q_packed[lane]=q_data[lane];
  end
  assign fifo_input={q_tag,q_col,q_packed,q_mask,q_last,q_error};
  assign {out_tag,out_col,out_packed,out_mask,out_last,out_error}=fifo_output;
  window_response_fifo2 #(.p_width(WIDTH)) fifo(.i_clk(clk),.i_rst_n(rst_n),.i_clear(configure),
    .i_valid(q_valid),.o_ready(q_ready),.i_data(fifo_input),.o_valid(out_valid),
    .i_ready(out_ready),.o_data(fifo_output),.o_busy(fifo_busy));
  assign frontend_ready=!fe_busy;
  assign fe_valid=fe_busy && !error_mode;
  assign fe_error=fe_busy && error_mode;
  assign fe_last=fe_beat;
  assign fe_col={3'd0,fe_beat};
  assign fe_mask=2'b01;
  assign fe_data[0]=16'(fe_position*32'd10+32'(fe_beat));
  assign fe_data[1]=16'd0;
  always @(posedge clk) begin
    if(!rst_n || configure) begin fe_busy<=0;fe_beat<=0;fe_position<=0;stalled=0;end
    else begin
      if(req_valid && req_ready) accepted++;
      if(frontend_valid && frontend_ready) begin
        if(!frontend_cols_valid || frontend_cols!=2 || frontend_q0!=0) $fatal(1,"descriptor mismatch");
        fe_busy<=1;fe_beat<=0;fe_position<=frontend_p0;launches++;
      end
      if(fe_valid && fe_ready) begin
        if(fe_beat) begin fe_busy<=0;fe_beat<=0;end
        else fe_beat<=1;
      end
      if(fe_error && q_valid && q_ready) fe_busy<=0;
      if(stalled && (!out_valid || fifo_output!==stalled_payload)) $fatal(1,"stalled window response changed");
      stalled=out_valid && !out_ready;
      if(stalled) stalled_payload=fifo_output;
      if(out_valid && out_ready) begin
        if(out_error) begin
          if(!error_mode || out_tag!=2 || !out_last || out_mask!=0) $fatal(1,"error response mismatch");
          errors++;
        end else begin
          if(error_mode || out_tag!=2'(delivered/2) || out_col!=4'(delivered%2) ||
             out_mask!=2'b01 || out_packed[0]!=16'((delivered/2)*10+delivered%2) ||
             out_last!=1'(delivered%2)) $fatal(1,"normal window response mismatch");
          delivered++;
        end
      end
    end
  end
  task automatic send(input int index);
    @(negedge clk);req_p0=32'(index);req_tag=2'(index);req_valid=1;
    do @(posedge clk);while(!req_ready);
    @(negedge clk);req_valid=0;
  endtask
  initial begin
    repeat(3) @(negedge clk);rst_n=1;
    fork
      begin for(int i=0;i<4;i++) send(i);end
      begin
        repeat(14) @(negedge clk);
        repeat(100) begin rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};out_ready=rng[0];@(negedge clk);end
        out_ready=1;
      end
    join
    wait(delivered==8 && !q_busy && !fifo_busy);
    @(negedge clk);configure=1;
    @(negedge clk);configure=0;error_mode=1;out_ready=0;
    send(2);
    wait(out_valid);
    if(!fifo_busy || !(q_busy || fifo_busy)) $fatal(1,"buffered error must keep the interface busy");
    repeat(6) @(negedge clk);
    out_ready=1;
    wait(errors==1 && !q_busy && !fifo_busy);
    @(negedge clk);configure=1;
    @(negedge clk);configure=0;error_mode=0;
    if(accepted!=5 || launches!=5 || delivered!=8 || errors!=1)
      $fatal(1,"window transaction accounting mismatch");
    $display("WINDOW_QUEUE_FIFO_PASS accepted=%0d launches=%0d beats=%0d errors=%0d",accepted,launches,delivered,errors);
    $finish;
  end
  initial begin #100000;$fatal(1,"window queue test timeout");end
endmodule
