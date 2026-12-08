`timescale 1ns/1ps
module tb_ranges;
  parameter int LANES=8;
  parameter bit CONTIG=1'b1;
  localparam int SAVED=LANES<=4 ? 4 : (1<<$clog2(LANES));
  logic [15:0] cfg_group,group_value,channel;
  logic [5:0][15:0] sources;
  logic [SAVED:0] range_value;
  logic [LANES:0] active,column,selected;
  logic [LANES-1:0] word_lane,chunk_lane;
  logic narrow,word_output;
  wire [SAVED:0] cfg_ref,cfg_new,transfer_ref,transfer_new;
  wire [5:0][SAVED:0] next_ref,next_new;
  wire [LANES-1:0] lane_ref,lane_new;
  wire after_ref,after_new;
  integer checks=0;
  conv_im2col_group_ranges_reference #(.p_lanes(LANES),.p_saved_group_lanes(SAVED),.p_narrow_lanes(8),.p_contiguous_chunk(CONTIG)) reference (
    .i_cfg_group_c(cfg_group),.i_group_c(group_value),.i_channel(channel),.i_channel_source(sources),
    .i_range(range_value),.i_active_lane(active),.i_column_lane(column),.i_word_lane(word_lane),
    .i_chunk_selected(selected),.i_chunk_lane(chunk_lane),.i_narrow_output(narrow),.i_word_output_q(word_output),
    .o_cfg_range(cfg_ref),.o_next_range(next_ref),.o_transfer_range(transfer_ref),.o_lane_allowed(lane_ref),.o_after_chunk(after_ref));
  conv_im2col_group_ranges #(.p_lanes(LANES),.p_saved_group_lanes(SAVED),.p_narrow_lanes(8),.p_contiguous_chunk(CONTIG)) candidate (
    .i_cfg_group_c(cfg_group),.i_group_c(group_value),.i_channel(channel),.i_channel_source(sources),
    .i_range(range_value),.i_active_lane(active),.i_column_lane(column),.i_word_lane(word_lane),
    .i_chunk_selected(selected),.i_chunk_lane(chunk_lane),.i_narrow_output(narrow),.i_word_output_q(word_output),
    .o_cfg_range(cfg_new),.o_next_range(next_new),.o_transfer_range(transfer_new),.o_lane_allowed(lane_new),.o_after_chunk(after_new));
  task automatic check;
    #1;checks++;
    if ({cfg_ref,next_ref,transfer_ref,lane_ref,after_ref} !== {cfg_new,next_new,transfer_new,lane_new,after_new})
      $fatal(1,"range outputs differ check=%0d group=%h channel=%h selected=%h",checks,group_value,channel,selected);
  endtask
  initial begin
    cfg_group=0;group_value=0;channel=0;sources=0;range_value=0;active=0;column=0;
    word_lane=0;selected=0;chunk_lane=0;narrow=0;word_output=0;
    for (int group_idx=0;group_idx<64;group_idx++) begin
      for (int channel_idx=0;channel_idx<64;channel_idx++) begin
        group_value=16'(group_idx);channel=16'(channel_idx);cfg_group=group_value;
        for (int step=0;step<=LANES;step++) begin
          selected=(LANES+1)'(1<<step);range_value=(SAVED+1)'($urandom);active=(LANES+1)'($urandom);column=(LANES+1)'($urandom);
          word_lane=LANES'($urandom);chunk_lane=LANES'($urandom);check();
        end
      end
    end
    for (int n=0;n<100000;n++) begin
      cfg_group=16'($urandom);group_value=16'($urandom);channel=16'($urandom);
      for(int k=0;k<6;k++) sources[k]=16'($urandom);
      range_value=(SAVED+1)'($urandom);active=(LANES+1)'($urandom);column=(LANES+1)'($urandom);
      word_lane=LANES'($urandom);selected=(LANES+1)'($urandom);chunk_lane=LANES'($urandom);
      narrow=1'($urandom);word_output=1'($urandom);check();
    end
    $display("RANGE_SHARE_COMPARE_PASS checks=%0d",checks);$finish;
  end
endmodule
