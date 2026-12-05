`timescale 1ns/1ps
// 仅用于观测：在首次预测启动后暂停正式缓存请求接收。
module rank_ready_stall(input wire logic clk, input wire logic trigger);
  integer stall_cycles;
  initial begin
    if (!$value$plusargs("RANK_STALL=%d", stall_cycles) || stall_cycles < 1)
      $fatal(1,"missing positive RANK_STALL");
    wait(trigger === 1'b1);
    @(negedge clk);
    force tb_conv_im2col_frontend.g_direct.dut.u_cache.g_window.u_window.u_request_path.req_ready = 1'b0;
    force tb_conv_im2col_frontend.g_direct.dut.u_cache.g_window.u_window.req_valid = 1'b0;
    $display("RANK_READY_STALL_BEGIN cycles=%0d",stall_cycles);
    repeat(stall_cycles) @(negedge clk);
    release tb_conv_im2col_frontend.g_direct.dut.u_cache.g_window.u_window.req_valid;
    release tb_conv_im2col_frontend.g_direct.dut.u_cache.g_window.u_window.u_request_path.req_ready;
    $display("RANK_READY_STALL_END");
  end
endmodule

bind tb_conv_im2col_frontend rank_ready_stall u_rank_ready_stall (
  .clk(clk), .trigger(g_direct.dut.pred_start)
);
