module tb_cache_pipeline #(
    parameter int DEMAND_DEPTH=4,
    parameter int BUS_WIDTH=32,
    parameter int READ_WIDTH=32,
    parameter int CACHE_SETS=8,
    parameter int CACHE_WAYS=2,
    parameter int LINE_BYTES=16,
    parameter bit CHECK_EXTENDED_SETS=0,
    parameter int HIT_LATENCY=(DEMAND_DEPTH>1 ? 2 : 1)
);
    localparam int READ_BYTES=READ_WIDTH/8;
    localparam int READ_SHIFT=$clog2(READ_BYTES);
    localparam int SET_STRIDE_BYTES=CACHE_SETS*LINE_BYTES;
    localparam int TRACK_BYTES=CHECK_EXTENDED_SETS ? 4096+16*SET_STRIDE_BYTES : 4096;
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0,cfg_valid=0,cfg_ready,cfg_bypass=0;
    logic cfg_windowed=1,cfg_prefetch_enable=0;
    logic [31:0] cfg_base=32'h1003,cfg_bytes=2042;
    logic req_valid=0,req_ready,rsp_valid,rsp_ready=0,rsp_error;
    logic rsp_success,rsp_failure;
    logic preview_valid=0,preview_index_valid=0;
    logic [31:0] preview_addr=0,preview_index=0;
    logic [31:0] req_addr=0,stat_hits,stat_misses,stat_read_bytes;
    logic [READ_WIDTH-1:0] rsp_data;
    logic req_geometry=0,req_event_first=0,hint_valid=0,hint_pending;
    logic [31:0] hint_next=32'hffffffff;
    logic req_window_index_valid=0;
    logic [31:0] req_window_index=3,req_window_epoch=0;
    logic [31:0] req_window_rank=32'hffffffff,req_window_progress=0;
    logic prefetch_valid=0,prefetch_ready;
    logic [31:0] prefetch_addr=0;
    logic [31:0] prefetch_window_rank=32'hffffffff;
    logic [31:0] stat_prefetch_lines,stat_prefetch_used,stat_prefetch_wasted;
    logic [31:0] stat_prefetch_unused,stat_prefetch_bytes,stat_prefetch_late;
    logic arvalid,arready,rvalid,rready,rlast;
    logic [31:0] araddr;
    logic [BUS_WIDTH-1:0] rdata;
    logic [7:0] arlen;
    logic [2:0] arsize;
    logic [1:0] arburst,rresp,mem_rresp;
    logic [31:0] epoch=1;
    logic block_ar=0,mem_active,fail_reads=0,req_expect_error=0;
    longint unsigned read_bytes,ar_count;
    int cycle=0,accepted=0,completed=0,cancelled=0,pending=0,peak=0,tests=0;
    int accepted_cycle[4096],completed_cycle[4096];
    logic [31:0] expected_address[4096];
    logic [31:0] expected_rank[4096];
    logic [31:0] expected_epoch[4096],expected_progress[4096];
    int rank_processed=0;
    logic [READ_WIDTH-1:0] expected_data[4096];
    logic [READ_BYTES-1:0] expected_mask[4096];
    logic expected_error[4096];
    bit stalled_response=0;
    logic [READ_WIDTH:0] stalled_value=0;
    int warm_accept_interval=0,warm_return_interval=0;
    bit check_highest_set=0;
    int highest_indexed=0,highest_physical=0,highest_fills=0,highest_clears=0,clear_cycles=0;

    conv_read_cache #(.SETS(CACHE_SETS),.WAYS(CACHE_WAYS),.LINE_BYTES(LINE_BYTES),
        .DEMAND_DEPTH(DEMAND_DEPTH),.BUS_WIDTH(BUS_WIDTH),.READ_WIDTH(READ_WIDTH)) dut(
        .cfg_geometry(1'b0),.prefetch_next_fragment(1'b0),
        .prefetch_window_index_valid(1'b0),.prefetch_window_index(0),
        .prefetch_window_epoch(0),.prefetch_window_rank,
        .prefetch_ref_valid(1'b0),.prefetch_ref_addr(0),.prefetch_ref_index_valid(1'b0),
        .prefetch_ref_index(0),.prefetch_ref_epoch(0),.*);
    assign stat_hits=dut.tb_observer.stat_hits;
    assign stat_misses=dut.tb_observer.stat_misses;
    assign stat_read_bytes=dut.tb_observer.stat_read_bytes;
    assign stat_prefetch_lines=dut.tb_observer.stat_prefetch_lines;
    assign stat_prefetch_used=dut.tb_observer.stat_prefetch_used;
    assign stat_prefetch_wasted=dut.tb_observer.stat_prefetch_wasted;
    assign stat_prefetch_unused=dut.tb_observer.stat_prefetch_unused;
    assign stat_prefetch_bytes=dut.tb_observer.stat_prefetch_bytes;
    assign stat_prefetch_late=dut.tb_observer.stat_prefetch_late;

    assign rresp=fail_reads ? 2'b10 : mem_rresp;
    axi_counted_memory #(.BUS_WIDTH(BUS_WIDTH),.TRACK_BASE(32'h1000),.TRACK_BYTES(TRACK_BYTES)) mem(
        .clk,.rst_n,.allocation_base(cfg_base),.allocation_bytes(cfg_bytes),.epoch,.block_ar,
        .arvalid,.arready,.araddr,.arlen,.arsize,.arburst,.rvalid,.rready,.rdata,
        .rresp(mem_rresp),.rlast,.read_bytes,.ar_count,.active(mem_active));

    always @(posedge clk) begin
        cycle=cycle+1;
        if(!rst_n) begin
            cancelled=cancelled+pending;pending=0;completed=accepted;rank_processed=accepted;stalled_response=0;
        end else begin
            if(stalled_response && (!rsp_valid || {rsp_error,rsp_data}!=stalled_value))
                $fatal(1,"response changed under backpressure");
            stalled_response=rsp_valid && !rsp_ready;
            stalled_value={rsp_error,rsp_data};
            if(req_valid && req_ready) begin
                logic [31:0] a;
                a={req_addr[31:READ_SHIFT],{READ_SHIFT{1'b0}}};
                if(accepted>=4096) $fatal(1,"scoreboard capacity");
                expected_address[accepted]=req_addr;
                expected_rank[accepted]=req_window_rank;
                expected_epoch[accepted]=req_window_epoch;
                expected_progress[accepted]=req_window_progress;
                expected_error[accepted]=req_expect_error || req_addr<cfg_base || req_addr>=cfg_base+cfg_bytes;
                expected_data[accepted]=0;expected_mask[accepted]=0;
                for(int b=0;b<READ_BYTES;b++) if(a+32'(b)>=cfg_base && a+32'(b)<cfg_base+cfg_bytes) begin
                    expected_mask[accepted][b]=1;
                    expected_data[accepted][b*8 +:8]=8'(((a+32'(b))*32'd29)^((a+32'(b))>>4)^epoch);
                end
                accepted_cycle[accepted]=cycle;accepted=accepted+1;pending=pending+1;
            end
            if(dut.g_window.u_window.req_fire) begin
                if(rank_processed>=accepted ||
                   dut.g_window.u_window.processing_request.rank !== expected_rank[rank_processed] ||
                   dut.g_window.u_window.processing_request.epoch !== expected_epoch[rank_processed] ||
                   dut.g_window.u_window.processing_request.progress !== expected_progress[rank_processed])
                    $fatal(1,"request rank or context mismatch at %0d",rank_processed);
                rank_processed++;
            end
            if(rsp_valid && rsp_ready) begin
                if(pending==0 || completed>=accepted) $fatal(1,"response without request");
                if(rsp_error!=expected_error[completed])
                    $fatal(1,"response error mismatch request=%0d address=%h got=%0d expected=%0d",
                           completed,expected_address[completed],rsp_error,expected_error[completed]);
                if(!rsp_error) for(int b=0;b<READ_BYTES;b++) if(expected_mask[completed][b])
                    if(rsp_data[b*8 +:8]!=expected_data[completed][b*8 +:8])
                        $fatal(1,"response data/order mismatch request=%0d address=%h got=%h expected=%h",
                               completed,expected_address[completed],rsp_data,expected_data[completed]);
                completed_cycle[completed]=cycle;completed=completed+1;pending=pending-1;
            end
            if(pending>peak) peak=pending;
            if(pending>DEMAND_DEPTH) $fatal(1,"accepted requests exceed capacity");
            if(cfg_valid && cfg_ready && (pending!=0 || mem_active || rvalid))
                $fatal(1,"configuration accepted before draining");
        end
    end

    always @(negedge clk) if(rst_n) begin
        if(32'(dut.g_window.u_window.outstanding_count)!=pending)
            $fatal(1,"cache credit count differs from accepted requests");
        if(32'(dut.g_window.u_window.outstanding_count)!=
           32'(dut.g_window.u_window.request_count)+32'(dut.g_window.u_window.response_count)+
           32'(dut.g_window.u_window.fg_state!=0))
            $fatal(1,"request and response queue ownership");
    end

    // 在缓存实际使用的集合端口上记录最高编号集合的请求、写入与清除。
    always @(posedge clk) if(rst_n && CHECK_EXTENDED_SETS) begin
        if(dut.g_window.u_window.clearing) begin
            clear_cycles++;
            if(32'(dut.g_window.u_window.clear_set)==32'(CACHE_SETS-1)) highest_clears++;
        end
        if(check_highest_set && req_valid && req_ready) begin
            if(32'(dut.g_window.u_window.incoming_request.set_index)!=32'(CACHE_SETS-1))
                $fatal(1,"request did not select the highest cache set");
            if(req_window_index_valid) highest_indexed++;
            else highest_physical++;
        end
        if(check_highest_set && dut.g_window.u_window.ram_wen &&
           32'(dut.g_window.u_window.fill_set)==32'(CACHE_SETS-1)) highest_fills++;
    end

    task automatic reset_cache;
        @(negedge clk);rst_n=0;req_valid=0;prefetch_valid=0;cfg_valid=0;rsp_ready=0;
        block_ar=0;fail_reads=0;req_expect_error=0;
        repeat(3) @(negedge clk);
        rst_n=1;
    endtask

    task automatic configure(input int new_epoch,input bit windowed=1,
                             input bit prefetch=0,input bit bypass=0);
        @(negedge clk);
        if(pending!=0 || mem_active || rvalid) $fatal(1,"configure called with pending work");
        epoch=32'(new_epoch);cfg_windowed=windowed;cfg_prefetch_enable=prefetch;cfg_bypass=bypass;
        req_window_index_valid=0;req_geometry=0;req_event_first=0;hint_valid=0;
        req_expect_error=0;cfg_valid=1;
        do @(posedge clk);while(!cfg_ready);
        @(negedge clk);cfg_valid=0;
        while(!req_ready) @(negedge clk);
    endtask

    // 非窗口地址采用异或集合索引，标签变化时同步选择对应的低位行号。
    function automatic logic [31:0] physical_set_address(input int tag_index,input int set_index);
        logic [31:0] tag_value,line_index;
        tag_value=32'(4096/SET_STRIDE_BYTES+1+tag_index);
        line_index=tag_value*32'(CACHE_SETS)+(32'(set_index)^(tag_value&32'(CACHE_SETS-1)));
        return line_index*32'(LINE_BYTES)+32'd4;
    endfunction

    function automatic logic [31:0] stream_address(input int index,input int mode);
        case(mode)
            0:return 32'h1004;
            1:return 32'h1100+32'(4*(index%16));
            2:return 32'h1014+32'((CHECK_EXTENDED_SETS ? SET_STRIDE_BYTES : LINE_BYTES)*((index*5)%13));
            3:case(index%4)
                0:return 32'h1002;
                1:return 32'h1004;
                2:return 32'h2000;
                default:return 32'h1014;
              endcase
            4:return 32'h1204;
            5:return 32'h1304;
            6:return 32'h1404+32'(LINE_BYTES*index);
            8:return physical_set_address(0,CACHE_SETS-1);
            9:return physical_set_address(index%(CACHE_WAYS+1),CACHE_SETS-1);
            default:return index%2!=0 ? 32'h17fc : 32'h1003;
        endcase
    endfunction

    task automatic stream(input int count,input int mode,input bit random_backpressure=0,
                          input bit expect_error=0);
        int sent;
        logic [31:0] random_state;
        sent=0;random_state=32'h84a3db21;
        @(negedge clk);req_valid=1;req_addr=stream_address(0,mode);req_expect_error=expect_error;
        while(sent<count) begin
            @(posedge clk);
            if(req_ready) sent=sent+1;
            @(negedge clk);
            if(sent<count) req_addr=stream_address(sent,mode);
            else req_valid=0;
            if(random_backpressure) begin
                random_state={random_state[30:0],random_state[31]^random_state[21]^random_state[1]^random_state[0]};
                rsp_ready=random_state[0] || random_state[3];
            end
        end
        req_expect_error=0;
    endtask

    task automatic drain;
        @(negedge clk);rsp_ready=1;
        while(pending!=0 || rsp_valid || !cfg_ready) @(negedge clk);
        if(mem_active || rvalid) $fatal(1,"memory response remains after drain");
    endtask

    task automatic read_rank(input logic [31:0] address, input logic [31:0] rank_value,
                             input logic [31:0] progress);
        @(negedge clk);
        req_addr=address;req_window_rank=rank_value;req_window_progress=progress;req_valid=1;
        do @(posedge clk);while(!req_ready);
        @(negedge clk);req_valid=0;
        drain();
    endtask

    task automatic offer_prefetch(input logic [31:0] address);
        @(negedge clk);prefetch_addr=address;prefetch_valid=1;
        do @(posedge clk);while(!prefetch_ready);
        @(negedge clk);
        if(dut.g_window.u_window.offer_rank_q !== prefetch_window_rank)
            $fatal(1,"prefetch rank was not captured");
        prefetch_valid=0;
    endtask

    task automatic report(input string name);
        tests=tests+1;
        $display("CACHE_PIPELINE_CASE name=%s accepted=%0d completed=%0d cancelled=%0d peak=%0d hits=%0d misses=%0d lookup_hits=%0d lookup_misses=%0d read_bytes=%0d ar_count=%0d",
                 name,accepted,completed-cancelled,cancelled,peak,stat_hits,stat_misses,
                 dut.g_window.u_window.tb_observer.stat_lookup_hits,dut.g_window.u_window.tb_observer.stat_lookup_misses,
                 read_bytes,ar_count);
    endtask

    task automatic verify_extended_sets;
        longint unsigned bytes_before;
        int clear_before,cycles_before;
        cfg_bytes=32'(TRACK_BYTES-3);
        configure(15);req_window_index_valid=1;req_window_index=32'(CACHE_SETS-1);
        check_highest_set=1;
        stream(1,8);drain();bytes_before=read_bytes;
        stream(8,8);drain();
        if(read_bytes!=bytes_before) $fatal(1,"highest-set resident reads generated AXI traffic");
        report("highest_set_indexed_reuse");

        configure(16);bytes_before=read_bytes;
        stream(CACHE_WAYS+1,9);drain();
        if(read_bytes-bytes_before!=(64'(CACHE_WAYS)+64'd1)*64'(LINE_BYTES))
            $fatal(1,"highest-set physical conflict did not fill every distinct line");
        bytes_before=read_bytes;
        stream(4*(CACHE_WAYS+1),9);drain();
        if(read_bytes==bytes_before) $fatal(1,"highest-set physical conflicts did not replace a line");
        report("highest_set_physical_conflicts");

        stream(1,8);drain();bytes_before=read_bytes;
        stream(4,8);drain();
        if(read_bytes!=bytes_before) $fatal(1,"highest-set preparation did not retain the line");
        clear_before=highest_clears;cycles_before=clear_cycles;
        configure(17);req_window_index_valid=1;req_window_index=32'(CACHE_SETS-1);
        if(highest_clears!=clear_before+1 || clear_cycles-cycles_before!=CACHE_SETS)
            $fatal(1,"cache configuration did not clear every set exactly once");
        bytes_before=read_bytes;
        stream(1,8);drain();
        if(read_bytes-bytes_before!=64'(LINE_BYTES))
            $fatal(1,"highest-set access did not refill after configuration");
        bytes_before=read_bytes;
        stream(4,8);drain();
        if(read_bytes!=bytes_before) $fatal(1,"highest-set refill did not become resident");
        report("highest_set_clear_and_reuse");
        if(highest_indexed==0 || highest_physical==0 || highest_fills==0)
            $fatal(1,"highest-set indexed, physical and fill coverage incomplete");
        $display("CACHE_SET_COVERAGE highest=%0d indexed=%0d physical=%0d fills=%0d clears=%0d clear_cycles=%0d stride=%0d",
                 CACHE_SETS-1,highest_indexed,highest_physical,highest_fills,highest_clears,
                 clear_cycles-cycles_before,SET_STRIDE_BYTES);
        check_highest_set=0;cfg_bytes=2042;configure(18);
    endtask

    initial begin
        longint unsigned old_bytes;
        int first;
        reset_cache();configure(1);
        @(negedge clk);block_ar=1;rsp_ready=0;
        repeat(3) @(negedge clk);
        stream(DEMAND_DEPTH,0);
        repeat(7) begin
            @(negedge clk);
            if(req_ready || cfg_ready || pending!=DEMAND_DEPTH) $fatal(1,"cold request credit handling");
        end
        if(stat_hits!=0 || stat_misses!=DEMAND_DEPTH) $fatal(1,"cold acceptance statistics");
        if(dut.g_window.u_window.tb_observer.stat_peak_outstanding!=DEMAND_DEPTH) $fatal(1,"peak outstanding counter");
        block_ar=0;drain();
        if(dut.g_window.u_window.tb_observer.stat_lookup_misses!=1 ||
           dut.g_window.u_window.tb_observer.stat_lookup_hits!=DEMAND_DEPTH-1)
            $fatal(1,"queued cold requests must retain their acceptance miss classification");
        report("cold_queue");

        stream(16,1);drain();
        old_bytes=read_bytes;first=accepted;
        stream(64,1);drain();
        for(int i=first;i<first+64;i++) begin
            if(completed_cycle[i]-accepted_cycle[i]!=HIT_LATENCY) $fatal(1,"warm response latency");
            if(i>first) begin
                if(accepted_cycle[i]-accepted_cycle[i-1]!=1 ||
                   completed_cycle[i]-completed_cycle[i-1]!=1) $fatal(1,"warm pipeline throughput");
            end
        end
        warm_accept_interval=1;warm_return_interval=1;
        if(read_bytes!=old_bytes) $fatal(1,"resident stream generated AXI reads");
        report("continuous_hits");

        @(negedge clk);rsp_ready=0;
        stream(DEMAND_DEPTH,1);
        repeat(12) begin
            @(negedge clk);
            if(req_ready || cfg_ready || !rsp_valid || pending!=DEMAND_DEPTH)
                $fatal(1,"response queue backpressure");
        end
        if(DEMAND_DEPTH==1) begin
            // 满队列保持请求，直到同一周期消费旧响应并接收新请求。
            req_valid=1;req_addr=32'h1008;
            repeat(4) begin
                @(negedge clk);
                if(req_ready || !rsp_valid || pending!=1) $fatal(1,"full single-entry queue accepted a request");
            end
            rsp_ready=1;
            @(posedge clk);
            if(!(req_valid && req_ready && rsp_valid && rsp_ready))
                $fatal(1,"single-entry queue did not replace the retired request");
            @(negedge clk);req_valid=0;
        end
        drain();
        if(read_bytes!=old_bytes) $fatal(1,"blocked hit stream generated AXI reads");
        report("blocked_responses");

        if(CHECK_EXTENDED_SETS) cfg_bytes=32'(TRACK_BYTES-3);
        configure(2);req_window_index_valid=1;
        stream(48,2,1);drain();
        report("conflicting_lines");

        cfg_bytes=2042;
        configure(3);stream(12,3,1);drain();
        report("ordered_range_errors");

        configure(4);old_bytes=read_bytes;
        @(negedge clk);fail_reads=1;block_ar=1;rsp_ready=0;
        repeat(3) @(negedge clk);
        stream(DEMAND_DEPTH,4,0,1);block_ar=0;drain();
        if(read_bytes-old_bytes!=64'(DEMAND_DEPTH*LINE_BYTES) || stat_hits!=0 ||
           dut.g_window.u_window.tb_observer.stat_lookup_misses!=DEMAND_DEPTH)
            $fatal(1,"failed fills were admitted to cache");
        @(negedge clk);fail_reads=0;
        stream(1,4);drain();old_bytes=read_bytes;
        stream(4,4);drain();
        if(read_bytes!=old_bytes) $fatal(1,"fill recovery did not cache data");
        report("fill_error_and_recovery");

        configure(5,1,1);prefetch_window_rank=32'h80000001;
        @(negedge clk);block_ar=1;rsp_ready=0;
        repeat(3) @(negedge clk);
        offer_prefetch(32'h1300);
        while(!arvalid) @(negedge clk);
        stream(DEMAND_DEPTH,5);
        if(stat_hits!=0 || stat_misses!=DEMAND_DEPTH || stat_prefetch_late!=DEMAND_DEPTH)
            $fatal(1,"prefetch acceptance statistics");
        block_ar=0;drain();
        if(stat_prefetch_lines!=1 || stat_prefetch_used!=1) $fatal(1,"prefetch demand reuse");
        report("pending_prefetch_acceptance");

        configure(6,1,1);prefetch_window_rank=32'hffffffff;
        @(negedge clk);block_ar=1;fail_reads=1;rsp_ready=0;
        repeat(3) @(negedge clk);
        offer_prefetch(32'h1300);
        while(!arvalid) @(negedge clk);
        stream(DEMAND_DEPTH,5,0,1);block_ar=0;drain();
        if(stat_prefetch_lines!=0 || stat_hits!=0) $fatal(1,"failed prefetch admitted data");
        @(negedge clk);fail_reads=0;
        stream(1,5);drain();
        report("prefetch_error_recovery");

        configure(6,1,1);
        @(negedge clk);block_ar=1;rsp_ready=0;
        repeat(3) @(negedge clk);
        stream(DEMAND_DEPTH,6);offer_prefetch(32'h1510);
        @(negedge clk);cfg_valid=1;
        repeat(8) begin
            @(negedge clk);
            if(cfg_ready || req_ready) $fatal(1,"configuration did not wait for outstanding work");
        end
        block_ar=0;rsp_ready=1;
        do @(posedge clk);while(!cfg_ready);
        @(negedge clk);cfg_valid=0;epoch=7;
        while(!req_ready) @(negedge clk);
        stream(4,6);drain();
        report("configuration_drain");

        configure(8);
        @(negedge clk);rsp_ready=0;
        stream(DEMAND_DEPTH,6);
        while(!rsp_valid) @(negedge clk);
        reset_cache();configure(9);
        stream(8,6,1);drain();
        if(cancelled!=DEMAND_DEPTH) $fatal(1,"reset did not cancel outstanding requests");
        report("reset_pending_work");

        // Interrupt a physical data-array write before its next clock edge.
        configure(30);
        @(negedge clk); rsp_ready=0;
        stream(1,6);
        begin : wait_fill
            bit observed;
            for (int timeout=0; timeout<1000 && !observed; timeout++) begin
                @(negedge clk);
                observed=dut.g_window.u_window.ram_wen;
            end
            if (!observed) $fatal(1,"fill write was not observed");
        end
        #1; rst_n=0; req_valid=0; prefetch_valid=0; cfg_valid=0; rsp_ready=0;
        #1;
        if (dut.g_window.u_window.ram_wen !== 1'b0) $fatal(1,"write enable remained active after reset");
        repeat(3) @(negedge clk);
        rst_n=1;
        configure(31);
        stream(8,6,1); drain();
        report("reset_during_fill_write");

        // Cancel a held response while the array continues speculative reads.
        configure(32);
        @(negedge clk);rsp_ready=0;
        stream(1,6);
        while(!rsp_valid) @(negedge clk);
        if (dut.g_window.u_window.spec_read_conflict) $fatal(1,"expected enabled speculative read");
        #1;rst_n=0;req_valid=0;prefetch_valid=0;cfg_valid=0;rsp_ready=0;
        repeat(3) @(negedge clk);
        rst_n=1;
        configure(33);
        stream(8,6,1);drain();
        report("reset_during_speculative_read");

        configure(10,1,0,1);stream(12,7,1);drain();
        if(stat_hits!=0 || dut.g_window.u_window.tb_observer.stat_lookup_hits!=0)
            $fatal(1,"bypass request counted as resident");
        report("bypass_clipped_words");

        configure(11,0);
        @(negedge clk);block_ar=1;rsp_ready=0;req_geometry=1;req_event_first=1;
        repeat(3) @(negedge clk);
        stream(1,0);
        repeat(6) begin
            @(negedge clk);
            if(req_ready || pending!=1 || !hint_pending) $fatal(1,"geometry request serialization");
        end
        hint_valid=1;hint_next=12;
        @(negedge clk);hint_valid=0;
        if(hint_pending) $fatal(1,"geometry hint completion");
        block_ar=0;drain();report("geometry_hint_order");

        // 相邻请求携带完整边界顺序，返回受阻时仍按接收顺序保存。
        configure(12);req_window_progress=32'd5;
        @(negedge clk);rsp_ready=0;req_valid=1;req_addr=32'h1004;req_window_rank=32'd4;
        do @(posedge clk);while(!req_ready);
        @(negedge clk);req_window_rank=32'd5;
        if(DEMAND_DEPTH==1) begin
            while(!rsp_valid) @(negedge clk);
            if(req_ready) $fatal(1,"full queue accepted a second rank request");
            rsp_ready=1;
            do @(posedge clk);while(!req_ready);
            if(!rsp_valid) $fatal(1,"rank request was not accepted with response retirement");
            @(negedge clk);rsp_ready=0;
        end else begin
            do @(posedge clk);while(!req_ready);
        end
        @(negedge clk);req_window_rank=32'hffffffff;req_valid=0;
        repeat(4) @(negedge clk);
        drain();req_window_progress=0;
        report("window_rank_boundary_backpressure");

        // progress之前的顺序可以替换，等于progress的顺序仍须保留。
        if(CACHE_WAYS==2) begin
            configure(13);req_window_index_valid=1;req_window_index=0;req_window_epoch=7;
            read_rank(32'h1104,32'd4,0);
            read_rank(32'h1204,32'd5,0);
            read_rank(32'h1304,32'd9,32'd5);
            old_bytes=read_bytes;
            read_rank(32'h1204,32'd5,32'd5);
            if(read_bytes!=old_bytes) $fatal(1,"rank equal to progress was evicted");
            read_rank(32'h1104,32'd4,32'd5);
            if(read_bytes==old_bytes) $fatal(1,"expired rank was not evicted");
            req_window_epoch=0;req_window_index_valid=0;req_window_progress=0;
        end else if(CACHE_WAYS==1) begin
            configure(13);req_window_index_valid=1;req_window_index=0;req_window_epoch=7;
            read_rank(32'h1104,32'd4,0);
            read_rank(32'h1204,32'd5,32'd5);
            old_bytes=read_bytes;
            read_rank(32'h1104,32'd4,32'd5);
            if(read_bytes==old_bytes) $fatal(1,"single-way replacement did not occur");
            req_window_epoch=0;req_window_index_valid=0;req_window_progress=0;
        end
        report("window_rank_replacement_boundary");

        if(CHECK_EXTENDED_SETS) verify_extended_sets();

        if(pending!=0 || accepted!=completed || peak!=DEMAND_DEPTH)
            $fatal(1,"final request accounting");
        $display("CACHE_PIPELINE_PASS tests=%0d accepted=%0d completed=%0d cancelled=%0d peak_outstanding=%0d warm_accept_interval=%0d warm_return_interval=%0d demand_depth=%0d ways=%0d",
                 tests,accepted,completed-cancelled,cancelled,peak,warm_accept_interval,warm_return_interval,
                 DEMAND_DEPTH,CACHE_WAYS);
        $finish;
    end
    initial begin #20000000;$fatal(1,"cache pipeline timeout");end
endmodule
