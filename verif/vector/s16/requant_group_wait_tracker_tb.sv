`timescale 1ns/1ps
module requant_group_wait_tracker_tb;
  logic clk=0,rst_n=0,candidate=0,accept=0,cancel=0;wire waiting;
  always #5 clk=~clk;
  requant_group_wait_tracker dut(.clk(clk),.rst_n(rst_n),.i_candidate(candidate),.i_accept(accept),.i_cancel(cancel),.o_waiting(waiting));
  task automatic tick;@(posedge clk);#1;@(negedge clk);endtask
  initial begin
    repeat(2)@(negedge clk);rst_n=1;candidate=1;#1;if(!waiting)$fatal(1,"Request did not assert");
    tick();candidate=0;#1;if(!waiting)$fatal(1,"Request dropped before acceptance");
    repeat(4)tick();if(!waiting)$fatal(1,"Request did not remain pending");
    candidate=1;accept=1;tick();accept=0;#1;if(waiting)$fatal(1,"Request repeated after acceptance");
    repeat(3)tick();if(waiting)$fatal(1,"Repeated request while candidate held");
    candidate=0;tick();candidate=1;#1;if(!waiting)$fatal(1,"Next request not armed");
    tick();candidate=0;cancel=1;tick();cancel=0;#1;if(waiting)$fatal(1,"Cancelled request remained pending");
    $display("REQUANT_GROUP_WAIT_PASS withdrawn=1 hold=1 accept=1 rearm=1 cancel=1");$finish;
  end
endmodule
