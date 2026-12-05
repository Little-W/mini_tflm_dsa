`timescale 1ns/1ps
module image_issue_model #(parameter bit CUT=0) (
  input logic clk,rst_n,start,abort,im2col,cfg_valid,job_conv,linear_busy,linear_finish,
  input logic window_busy,frontend_busy,frontend_ready,command_valid,done,
  input logic [31:0] command_address,
  output logic start_ready,accept,issue_valid,error_pending,
  output logic [31:0] issue_address
);
  logic pending,active;
  logic [31:0] saved_address;
  logic resource_ready,direct_issue;
  assign resource_ready = !active && !pending && (!linear_busy || linear_finish) &&
      !window_busy && (!frontend_busy || job_conv);
  assign start_ready = !cfg_valid && resource_ready;
  assign accept = start && !abort && im2col && start_ready;
  assign direct_issue = CUT ?
      (start && !abort && im2col && !cfg_valid && !active && !pending &&
       !linear_busy && !window_busy && (!frontend_busy || job_conv) && command_valid) :
      (accept && command_valid);
  assign issue_valid = pending || direct_issue;
  assign issue_address = pending ? saved_address : command_address;
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin pending<=0;active<=0;error_pending<=0;saved_address<=0;end
    else begin
      if(accept) begin
        active<=1;
        saved_address<=command_address;
        error_pending<=!command_valid;
        if(command_valid) pending<=CUT ? (linear_busy || !frontend_ready) : !frontend_ready;
        else pending<=0;
      end
      if(pending && frontend_ready) pending<=0;
      if(active && done) begin active<=0;pending<=0;end
      if(cfg_valid && !active && !pending && !linear_busy && !window_busy && !frontend_busy)
        error_pending<=0;
    end
  end
endmodule

module tb_image_cut;
  logic clk=0,rst_n=0,start=0,abort=0,im2col=1,cfg_valid=0,job_conv=1;
  logic linear_busy=0,linear_finish=0,window_busy=0,frontend_busy=0,frontend_ready=1;
  logic command_valid=1,done=0;
  logic [31:0] command_address=0;
  logic old_ready,new_ready,old_accept,new_accept,old_valid,new_valid,old_error,new_error;
  logic [31:0] old_address,new_address;
  logic [31:0] old_issued[16],new_issued[16];
  int old_count=0,new_count=0,accepted_count=0,checks=0;
  always #5 clk=~clk;
  image_issue_model #(.CUT(0)) original(.clk,.rst_n,.start,.abort,.im2col,.cfg_valid,.job_conv,
    .linear_busy,.linear_finish,.window_busy,.frontend_busy,.frontend_ready,.command_valid,.done,
    .command_address,.start_ready(old_ready),.accept(old_accept),.issue_valid(old_valid),
    .error_pending(old_error),.issue_address(old_address));
  image_issue_model #(.CUT(1)) candidate(.clk,.rst_n,.start,.abort,.im2col,.cfg_valid,.job_conv,
    .linear_busy,.linear_finish,.window_busy,.frontend_busy,.frontend_ready,.command_valid,.done,
    .command_address,.start_ready(new_ready),.accept(new_accept),.issue_valid(new_valid),
    .error_pending(new_error),.issue_address(new_address));

  always @(posedge clk) if(rst_n) begin
    if(old_ready!==new_ready || old_accept!==new_accept || old_error!==new_error)
      $fatal(1,"command control mismatch");
    if(old_accept) accepted_count++;
    if(old_valid && frontend_ready) begin old_issued[old_count]=old_address;old_count++;end
    if(new_valid && frontend_ready) begin new_issued[new_count]=new_address;new_count++;end
    if(old_count>new_count+1 || new_count>old_count)
      $fatal(1,"incorrect output ordering");
    for(int i=0;i<new_count;i++) if(old_issued[i]!==new_issued[i])
      $fatal(1,"descriptor payload changed");
  end
  task automatic check(input bit cond,input string message);
    checks++;if(!cond) $fatal(1,"%s",message);
  endtask
  task automatic complete_job;
    @(negedge clk);done=1;
    @(negedge clk);done=0;
  endtask
  initial begin
    repeat(2) @(negedge clk);rst_n=1;
    // 线性返回末拍接收图像描述符，候选方案在下一周期发送。
    linear_busy=1;linear_finish=1;start=1;command_address=32'h1000;
    #1;check(old_accept && new_accept && old_valid && !new_valid,"linear transition admission");
    @(negedge clk);start=0;linear_busy=0;linear_finish=0;
    #1;check(!old_valid && new_valid && new_address==32'h1000,"saved transition descriptor");
    @(negedge clk);check(old_count==1 && new_count==1,"transition descriptor delivery");
    complete_job();

    // 普通图像请求可在接收周期直接传递。
    @(negedge clk);start=1;command_address=32'h2000;
    #1;check(old_accept && new_accept && old_valid && new_valid,"direct descriptor latency");
    @(negedge clk);start=0;
    check(old_count==2 && new_count==2,"direct descriptor delivery");
    complete_job();

    // 下游停顿期间地址保持稳定，恢复后顺序一致。
    @(negedge clk);frontend_ready=0;start=1;command_address=32'h3000;
    @(negedge clk);start=0;command_address=32'hdeadbeef;
    repeat(3) begin
      #1;check(old_valid && new_valid && old_address==32'h3000 && new_address==32'h3000,"backpressure retention");
      @(negedge clk);
    end
    frontend_ready=1;
    @(negedge clk);check(old_count==3 && new_count==3,"backpressured delivery");
    complete_job();

    // 中止和配置周期禁止接收；无效命令产生相同错误状态。
    @(negedge clk);abort=1;start=1;command_address=32'h4000;
    #1;check(!old_accept && !new_accept,"abort admission");
    @(negedge clk);abort=0;cfg_valid=1;
    #1;check(!old_accept && !new_accept,"configuration admission");
    @(negedge clk);cfg_valid=0;command_valid=0;
    #1;check(old_accept && new_accept && !old_valid && !new_valid,"invalid descriptor admission");
    @(negedge clk);start=0;
    #1;check(old_error && new_error,"invalid descriptor error");
    complete_job();
    @(negedge clk);cfg_valid=1;
    @(negedge clk);cfg_valid=0;command_valid=1;
    #1;check(!old_error && !new_error,"configuration clears error");

    // 后续描述符继续以原有接收间隔执行。
    for(int i=0;i<2;i++) begin
      @(negedge clk);start=1;command_address=32'h5000+32'(i);
      #1;check(old_accept && new_accept && old_valid && new_valid,"repeated descriptor latency");
      @(negedge clk);start=0;
      complete_job();
    end
    @(negedge clk);
    check(accepted_count==6 && old_count==5 && new_count==5,"final accounting");
    $display("IMAGE_CUT_PASS checks=%0d accepted=%0d delivered=%0d",checks,accepted_count,new_count);
    $finish;
  end
  initial begin #100000;$fatal(1,"image cut timeout");end
endmodule
