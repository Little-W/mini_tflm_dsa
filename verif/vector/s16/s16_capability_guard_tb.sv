`timescale 1ns/1ps
module s16_capability_guard_tb;
  wire [53:0] allowed;
  wire disabled, no_vector, no_storage, wrong_window;
  for(genvar t=0;t<3;t++) begin : g_tile
    for(genvar p=0;p<3;p++) begin : g_pe
      for(genvar b=0;b<2;b++) begin : g_bus
        for(genvar n=0;n<3;n++) begin : g_banks
          localparam int TILE=8<<t, PE=4<<p, BUS=32<<b, BANKS=6+n;
          s16_spatial_qualification #(.p_enabled(1),.p_vector_capable(1),.p_shared_capable(1),
            .p_tile(TILE),.p_pe_count(PE),.p_bus_width(BUS),.p_window_lanes(BUS/8),.p_shared_banks(BANKS))
            dut(.o_allowed(allowed[18*t+6*p+3*b+n]));
        end
      end
    end
  end
  s16_spatial_qualification #(.p_enabled(0),.p_vector_capable(1),.p_shared_capable(1)) a(.o_allowed(disabled));
  s16_spatial_qualification #(.p_enabled(1),.p_vector_capable(0),.p_shared_capable(1)) b(.o_allowed(no_vector));
  s16_spatial_qualification #(.p_enabled(1),.p_vector_capable(1),.p_shared_capable(0)) c(.o_allowed(no_storage));
  s16_spatial_qualification #(.p_enabled(1),.p_vector_capable(1),.p_shared_capable(1),.p_window_lanes(4)) d(.o_allowed(wrong_window));
  initial begin
    #1;
    for(int t=0;t<3;t++) for(int p=0;p<3;p++) for(int b=0;b<2;b++) for(int n=0;n<3;n++)
      if(allowed[18*t+6*p+3*b+n] !== (t==1 && p==1 && b==1 && n==1))
        $fatal(1,"Unexpected qualification TILE=%0d PE=%0d BUS=%0d BANKS=%0d",8<<t,4<<p,32<<b,6+n);
    if(disabled || no_vector || no_storage || wrong_window) $fatal(1,"Invalid qualification accepted");
    $display("S16_CAPABILITY_GUARD_PASS combinations=58");$finish;
  end
endmodule
