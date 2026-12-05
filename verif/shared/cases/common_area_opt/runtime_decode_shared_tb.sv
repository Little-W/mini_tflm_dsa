module runtime_decode_check #(parameter int W = 32)(output bit done);
  logic clk = 0;
  always #5 clk = !clk;
  logic rst_n, cfg_valid, cfg_ready, tile_commit;
  logic [11:0] state;
  logic [2:0] equal, last;
  logic [1:0][W-1:0] advance;
  wire [2:0][W-1:0] expected, actual;
  runtime_decode_reference #(.p_width(W)) reference_dut
    (clk, rst_n, cfg_valid, cfg_ready, tile_commit, state, equal, last, advance, expected);
  runtime_decode_candidate #(.p_width(W)) candidate_dut
    (clk, rst_n, cfg_valid, cfg_ready, tile_commit, state, equal, last, advance, actual);

  task automatic cycle;
    @(posedge clk); #1;
    if (expected !== actual) $fatal(1, "宽度 %0d 的解码寄存器不一致", W);
    @(negedge clk);
  endtask

  initial begin
    done = 0;
    rst_n=1; cfg_valid=0; cfg_ready=0; tile_commit=0; state='0;
    equal='0; last='0; advance='0;
    @(negedge clk);
    state[4]=1; cycle();
    for (int pattern=0; pattern<4096; pattern++) begin
      state=12'(pattern); equal=3'($urandom); last=3'($urandom);
      advance[0]=W'({$urandom,$urandom}); advance[1]=W'({$urandom,$urandom});
      cycle();
    end
    for (int i=0; i<50000; i++) begin
      rst_n=($urandom_range(0,15)!=0); cfg_valid=1'($urandom); cfg_ready=1'($urandom);
      tile_commit=1'($urandom); state=12'($urandom); equal=3'($urandom); last=3'($urandom);
      advance[0]=W'({$urandom,$urandom}); advance[1]=W'({$urandom,$urandom});
      if (i%7==0) state[$urandom_range(0,11)]=$urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%11==0) equal[$urandom_range(0,2)]=$urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%13==0) last[$urandom_range(0,2)]=$urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%17==0) tile_commit=$urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%19==0) advance[0][$urandom_range(0,W-1)]=$urandom_range(0,1) ? 1'bx : 1'bz;
      cycle();
    end
    done=1;
  end
endmodule

module runtime_decode_shared_tb;
  wire [2:0] done;
  runtime_decode_check #(1) c0(done[0]);
  runtime_decode_check #(7) c1(done[1]);
  runtime_decode_check #(32) c2(done[2]);
  initial begin
    wait (&done);
    $display("共享解码更新的逐周期四态比较通过");
    $finish;
  end
endmodule
