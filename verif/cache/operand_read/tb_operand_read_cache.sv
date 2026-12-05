`timescale 1ns/1ps
module tb_operand_read_cache;
    parameter int DW=32;
    logic clk=0, rst_n=0, flush=0, prefetch_enable=1;
    always #5 clk=~clk;
    logic s_arvalid=0,s_arready,s_rvalid,s_rready=0,s_rlast;
    logic [31:0] s_araddr=0;
    logic [7:0] s_arlen=0;
    logic [2:0] s_arsize=0;
    logic [1:0] s_arburst=1,s_rresp;
    logic [DW-1:0] s_rdata;
    logic m_arvalid,m_arready=1,m_rvalid,m_rready,m_rlast;
    logic [31:0] m_araddr;
    logic [7:0] m_arlen;
    logic [2:0] m_arsize;
    logic [1:0] m_arburst,m_rresp;
    logic [DW-1:0] m_rdata;
    logic idle, memory_active=0;
    logic [31:0] memory_base;
    logic [7:0] memory_beat, memory_length;
    logic [2:0] memory_size;
    integer memory_commands=0, wide_commands=0, prefetch_setting=1;

    operand_read_cache #(.DW(DW),.A_BYTES(256),.B_BYTES(256)) dut (
        .clk,.rst_n,.flush,.prefetch_enable,
        .a_base(32'h1000),.a_bytes(32'd256),.b_base(32'h2000),.b_bytes(32'd256),
        .s_arvalid,.s_arready,.s_araddr,.s_arlen,.s_arsize,.s_arburst,
        .s_rvalid,.s_rready,.s_rdata,.s_rresp,.s_rlast,
        .m_arvalid,.m_arready,.m_araddr,.m_arlen,.m_arsize,.m_arburst,
        .m_rvalid,.m_rready,.m_rdata,.m_rresp,.m_rlast,.idle
    );

    function automatic [DW-1:0] sample(input logic [31:0] address);
        sample=DW'({(32'hb713_5a91 ^ address), (32'h2468_ace0 ^ address)});
    endfunction
    assign m_rvalid=memory_active;
    assign m_rdata=sample(memory_base+(32'(memory_beat)<<memory_size));
    assign m_rlast=memory_beat==memory_length;
    assign m_rresp=0;
    always @(posedge clk) begin
        if (!rst_n) begin
            memory_active<=0;
            memory_commands<=0;
            wide_commands<=0;
        end else begin
            if (m_arvalid && m_arready) begin
                if(memory_active) $fatal(1,"unexpected concurrent memory command");
                memory_active<=1;memory_base<=m_araddr;memory_length<=m_arlen;
                memory_size<=m_arsize;memory_beat<=0;memory_commands<=memory_commands+1;
                if(m_arlen==15) wide_commands<=wide_commands+1;
            end
            if(m_rvalid && m_rready) begin
                if(m_rlast) memory_active<=0;
                else memory_beat<=memory_beat+1;
            end
        end
    end

    task automatic read_burst(input logic [31:0] address, input logic [2:0] size,
                              input int expected_new_commands);
        integer previous,received,waits;
        logic [DW-1:0] held;
        previous=memory_commands; received=0; waits=0;
        @(negedge clk);s_araddr=address;s_arlen=3;s_arsize=size;s_arvalid=1;
        do begin
            @(posedge clk);
            if(waits++>1000) $fatal(1,"request timeout");
        end while(!s_arready);
        @(negedge clk);s_arvalid=0;s_rready=0;
        waits=0;
        do begin
            @(posedge clk);
            if(waits++>1000) $fatal(1,"response timeout");
        end while(!s_rvalid);
        held=s_rdata;
        repeat(3) begin
            @(posedge clk);
            if(!s_rvalid || s_rdata!==held) $fatal(1,"stalled response changed");
        end
        @(negedge clk);s_rready=1;
        while(received<4) begin
            @(posedge clk);
            if(s_rvalid && s_rready) begin
                if(s_rdata!==sample(address+(32'(received)<<size)) || s_rresp!==0 || s_rlast!==(received==3))
                    $fatal(1,"response differs width=%0d addr=%h beat=%0d data=%h",DW,address,received,s_rdata);
                received=received+1;
            end
        end
        @(negedge clk);s_rready=0;
        waits=0;
        while(!idle || memory_active) begin
            @(negedge clk);
            if(waits++>1000) $fatal(1,"retirement timeout");
        end
        if(memory_commands-previous!=expected_new_commands)
            $fatal(1,"unexpected cache hit/miss width=%0d address=%h",DW,address);
    endtask

    initial begin
        if (!$value$plusargs("PREFETCH=%d",prefetch_setting)) prefetch_setting=1;
        if(prefetch_setting!=0 && prefetch_setting!=1) $fatal(1,"invalid prefetch setting");
        prefetch_enable=prefetch_setting!=0;
        repeat(4) @(negedge clk);rst_n=1;
        repeat(4) @(negedge clk);
        if(DW==32) begin
            read_burst(32'h1010,2,1);read_burst(32'h1010,2,0);
            read_burst(32'h2000,2,1);read_burst(32'h2000,2,0);
        end else begin
            read_burst(32'h1010,3,1);read_burst(32'h1010,3,1);
            read_burst(32'h2000,3,1);read_burst(32'h2000,3,1);
            read_burst(32'h1010,2,1);read_burst(32'h1010,2,1);
        end
        @(negedge clk);flush=1;
        @(negedge clk);flush=0;
        repeat(4) @(negedge clk);
        read_burst(32'h1010,DW==32 ? 2 : 3,1);
        if(wide_commands != ((DW==32 && prefetch_setting==1) ? 3 : 0))
            $fatal(1,"unexpected prefetch count");
        $display("OPERAND_READ_PASS width=%0d prefetch=%0d commands=%0d",DW,prefetch_setting,memory_commands);
        $finish;
    end
endmodule
