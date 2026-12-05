module tiny_tb;
  initial begin
    if (!$test$plusargs("launcher_check")) $fatal(1, "missing launcher_check");
    $display("VCS_LAUNCHER_TEST_PASSED");
    $finish;
  end
endmodule
