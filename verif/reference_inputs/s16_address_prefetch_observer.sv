`default_nettype none
// 检查向量引擎启动十六位写回时上一边沿保存的地址。
module s16_address_prefetch_observer (
  input wire logic clk, rst_n,
  input wire logic [31:0] i_address,
  input wire logic [31:0] i_snapshot_address, i_pool_address,
  input wire logic i_snapshot_valid, i_pool_start
);
  logic [31:0] saved_address;
  logic saved_valid;
  longint unsigned snapshot_checks=0, pool_checks=0;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) saved_valid<=1'b0;
    else begin
      saved_address<=i_address;
      saved_valid<=1'b1;
      if (i_snapshot_valid || i_pool_start) begin
        assert(saved_valid && saved_address===i_address)
          else $fatal(1,"S16 precomputed output address differs at write launch");
        if (i_snapshot_valid) assert(i_snapshot_address===i_address)
          else $fatal(1,"S16 snapshot address differs at write launch");
        if (i_pool_start) assert(i_pool_address===i_address)
          else $fatal(1,"S16 pool address differs at write launch");
        if (i_snapshot_valid) snapshot_checks<=snapshot_checks+1;
        if (i_pool_start) pool_checks<=pool_checks+1;
      end
    end
  end
  final $display("S16_ADDRESS_PREFETCH_CHECK snapshot_cycles=%0d pool_starts=%0d",snapshot_checks,pool_checks);
endmodule
bind vector_engine s16_address_prefetch_observer u_s16_address_prefetch_observer (
  .clk(clk),.rst_n(rst_n),.i_address(write_origin_next),
  .i_snapshot_address(o_s16_snapshot_address),.i_pool_address(o_s16_pool_address),
  .i_snapshot_valid(o_s16_snapshot_valid),.i_pool_start(o_s16_pool_start));
`default_nettype wire
