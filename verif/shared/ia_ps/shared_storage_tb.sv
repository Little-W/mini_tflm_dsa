`timescale 1ns/1ps
module shared_storage_tb #(
    parameter int BANK_BYTES=2048,
    parameter int BANK_COUNT=7,
    localparam int ADDR_BITS=$clog2(BANK_COUNT*BANK_BYTES/16)
) (
    input logic clk,rst_n,cfg_valid,direct_mode,
    input logic [$clog2(BANK_COUNT+1)-1:0] cfg_ia_banks,
    input logic [31:0] cfg_pool_bank_words,cfg_pool_bank_count,cfg_directory_stride,
    input logic [1:0] ia_read_en,ia_write_en,
    input logic [ADDR_BITS-1:0] ia_read_addr[0:1],ia_write_addr[0:1],
    input logic [127:0] ia_write_data[0:1],input logic [15:0] ia_write_mask[0:1],
    output wire [127:0] ia_read_data[0:1],
    input logic [3:0] direct_read_en,direct_write_en,
    input logic [ADDR_BITS-1:0] direct_read_addr[0:3],direct_write_addr[0:3],
    input logic [127:0] direct_write_data[0:3],
    output wire [3:0] memory_read_en,memory_write_en,
    output wire [ADDR_BITS-1:0] memory_read_addr[0:3],memory_write_addr[0:3],
    output wire [127:0] memory_read_data[0:3],memory_write_data[0:3],
    output wire memory_fault,
    input logic frame_request,frame_accept,input logic [3:0] frame_id,
    input logic [31:0] frame_rows,frame_reserve_rows,input logic [2:0] frame_word_cap,
    input logic frame_init,frame_final,force_raw_i,
    output wire frame_ready,frame_pressure,capacity_fault,frame_complete,
    input logic write_valid,write_frame_end,replay_trigger,input logic [511:0] write_data,
    output wire [511:0] replay_data,output wire replay_valid,
    output wire prepare_start,capture_valid,commit_valid,prefetch_fire,
    output wire [511:0] commit_data,output wire [15:0] frame_valid,
    output wire [31:0] frame_lengths[0:15],output wire configuration_ready
);
    wire [3:0] store_read_en,store_write_en;
    wire [ADDR_BITS-1:0] store_read_addr[0:3],store_write_addr[0:3];
    wire [127:0] store_write_data[0:3];
    assign memory_read_en=direct_mode ? direct_read_en : store_read_en;
    assign memory_write_en=direct_mode ? direct_write_en : store_write_en;
    for(genvar port=0;port<4;port++) begin:g_ports
        assign memory_read_addr[port]=direct_mode ? direct_read_addr[port] : store_read_addr[port];
        assign memory_write_addr[port]=direct_mode ? direct_write_addr[port] : store_write_addr[port];
        assign memory_write_data[port]=direct_mode ? direct_write_data[port] : store_write_data[port];
    end
    ia_ps_shared_ram #(.BANK_BYTES(BANK_BYTES),.TOTAL_BYTES(BANK_BYTES*BANK_COUNT),
        .IA_ADDR_BITS(ADDR_BITS),.PS_ADDR_BITS(ADDR_BITS)) shared_ram (
        .clk(clk),.rst_n(rst_n),.cfg_valid(cfg_valid),.cfg_ia_banks(cfg_ia_banks),.capacity_fault(memory_fault),
        .ia_read_en(ia_read_en),.ia_read_addr(ia_read_addr),.ia_read_data(ia_read_data),
        .ia_write_en(ia_write_en),.ia_write_addr(ia_write_addr),.ia_write_data(ia_write_data),.ia_write_mask(ia_write_mask),
        .ps_read_en(memory_read_en),.ps_read_addr(memory_read_addr),.ps_read_data(memory_read_data),
        .ps_write_en(memory_write_en),.ps_write_addr(memory_write_addr),.ps_write_data(memory_write_data));
    ps_frame_store #(.MAX_FRAME_ROWS(BANK_BYTES/8),.FRAME_COUNT(16),
        .POOL_BYTES(BANK_BYTES*(BANK_COUNT-1)),.BANK_BYTES(BANK_BYTES),
        .EXTERNAL_RAM(1),.DIRECTORY_ROWS(1024),.RAM_ADDR_BITS(ADDR_BITS)) dut (
        .clk(clk),.rst_n(rst_n),.cfg_valid(cfg_valid),.cfg_pool_bank_words(cfg_pool_bank_words),
        .cfg_directory_stride(cfg_directory_stride),.cfg_pool_bank_count(cfg_pool_bank_count),
        .ram_read_en(store_read_en),.ram_read_addr(store_read_addr),.ram_read_data(memory_read_data),
        .ram_write_en(store_write_en),.ram_write_addr(store_write_addr),.ram_write_data(store_write_data),
        .frame_request(frame_request),.frame_accept(frame_accept),.frame_id(frame_id),.frame_rows(frame_rows),
        .frame_reserve_rows(frame_reserve_rows),.frame_word_cap(frame_word_cap),
        .frame_init(frame_init),.frame_final(frame_final),.force_raw_i(force_raw_i),
        .frame_ready(frame_ready),.frame_pressure(frame_pressure),.capacity_fault(capacity_fault),.frame_complete(frame_complete),
        .write_valid(write_valid),.write_data(write_data),.write_frame_end(write_frame_end),
        .replay_trigger(replay_trigger),.replay_data(replay_data),.replay_valid(replay_valid));
    assign prepare_start=dut.prepare_start;
    assign capture_valid=dut.encoder_start;
    assign commit_valid=dut.encode_commit_valid;
    assign commit_data=dut.encode_commit_packet;
    assign prefetch_fire=dut.prefetch_fire;
    assign frame_valid=dut.frame_valid;
    assign configuration_ready=dut.configuration_ready;
    for(genvar frame=0;frame<16;frame++) begin:g_frame
        assign frame_lengths[frame]=32'(dut.frame_lengths[frame]);
    end
endmodule
