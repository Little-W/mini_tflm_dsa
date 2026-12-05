module role_ram_byte_tb;
  logic clk = 0;
  always #5 clk = !clk;
  logic access, ae, ar, aw, be, bw;
  logic [6:0] aa, ba;
  logic [127:0] ad, bd;
  logic [15:0] mask;
  wire [127:0] ra0, rb0, ra1, rb1;
  ia_ps_role_ram #(.p_depth(128), .p_addr_width(7)) reference_dut (
    .clk(clk), .i_access_enable(access), .i_a_enable(ae), .i_a_read_allowed(ar),
    .i_a_write(aw), .i_a_addr(aa), .i_a_data(ad), .i_a_mask(mask), .o_a_data(ra0),
    .i_b_enable(be), .i_b_write(bw), .i_b_addr(ba), .i_b_data(bd), .o_b_data(rb0));
  role_ram_byte_candidate #(.p_depth(128), .p_addr_width(7)) candidate_dut (
    .clk(clk), .i_access_enable(access), .i_a_enable(ae), .i_a_read_allowed(ar),
    .i_a_write(aw), .i_a_addr(aa), .i_a_data(ad), .i_a_mask(mask), .o_a_data(ra1),
    .i_b_enable(be), .i_b_write(bw), .i_b_addr(ba), .i_b_data(bd), .o_b_data(rb1));

  task automatic cycle;
    @(posedge clk); #1;
    if (ra0 !== ra1 || rb0 !== rb1) $fatal(1, "双端口存储读取结果不一致");
    @(negedge clk);
  endtask

  initial begin
    access=1; ae=0; ar=1; aw=0; be=0; bw=1; aa=0; ba=0; ad=0; bd=0; mask='1;
    @(negedge clk);
    for (int i=0; i<128; i++) begin ba=7'(i); bd={$urandom,$urandom,$urandom,$urandom}; cycle(); end
    for (int i=0; i<20000; i++) begin
      access=1'($urandom); ae=1'($urandom); ar=1'($urandom); aw=1'($urandom);
      be=1'($urandom); bw=1'($urandom); aa=7'($urandom); ba=7'($urandom);
      ad={$urandom,$urandom,$urandom,$urandom}; bd={$urandom,$urandom,$urandom,$urandom}; mask=16'($urandom);
      if (i%19 == 0) ad[$urandom_range(0,127)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%23 == 0) ae = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%29 == 0) ar = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%31 == 0) mask[$urandom_range(0,15)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%37 == 0) aa[$urandom_range(0,6)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%41 == 0) ba[$urandom_range(0,6)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      // 双端口同址写入时令重叠字节相同，避免依赖两个进程的写入顺序。
      if (aw && bw && aa == ba) bd = ad;
      cycle();
    end
    $display("双端口存储逐周期比较通过");
    $finish;
  end
endmodule
