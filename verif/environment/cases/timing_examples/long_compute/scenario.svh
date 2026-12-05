    integer trace_fd;
    integer job=0;
    integer done_count=0, done_rises=0;
    logic previous_done=0;
    always @(posedge clk) begin
        if(rst_n) begin
            if(done_valid && done_ready) done_count=done_count+1;
            if(done_valid && !previous_done) done_rises=done_rises+1;
        end
        previous_done=done_valid;
    end

    initial begin : run_sequence
        string config_path, init_path, golden_path;
        integer errors;
        longint unsigned start_cycle;
        for(integer i=0;i<64;i++) cfg[i]=0;
        repeat(5) @(negedge clk);
        rst_n=1;
        repeat(3) @(negedge clk);
        for(integer next_job=1;next_job<=2;next_job++) begin
            assert(sa_ready && !done_valid) else $fatal(1,"NPU must accept next task");
            job=next_job;
            config_path=$sformatf("job%0d_config.mem",job);
            init_path=$sformatf("job%0d_init.mem",job);
            golden_path=$sformatf("job%0d_golden.mem",job);
            $readmemh(config_path,cfg);
            $readmemh(init_path,u_mem.mem);
            $readmemh(golden_path,golden);
            new_job=1;
            @(negedge clk); new_job=0;
            start_cycle=cycle;
            calc_start=1;
            @(negedge clk); calc_start=0;
            while(!done_valid && cycle-start_cycle<20000) @(negedge clk);
            assert(done_valid && err_code==0) else $fatal(1,"Task did not complete successfully");
            assert(u_mem.count==0 && !u_mem.rd_active && !u_mem.rvalid &&
                   !u_mem.wr_active && !u_mem.bvalid && u_dut.dma_idle)
                else $fatal(1,"Completion requires all AXI transactions drained");
            errors=0;
            for(integer i=0;i<WORDS;i++) begin
                if(u_mem.mem[i]!==golden[i]) begin
                    if(errors<8) $display("MISMATCH job=%0d address=%h actual=%h expected=%h",job,i*4,u_mem.mem[i],golden[i]);
                    errors++;
                end
            end
            assert(errors==0) else $fatal(1,"Output or memory preservation differs");
            assert(write_bytes==cfg[3]*cfg[5]) else $fatal(1,"Output write byte count differs");
            $display("JOB_PASS job=%0d start_cycle=%0d done_cycle=%0d elapsed=%0d checked_words=%0d read_bytes=%0d read_requests=%0d write_bytes=%0d",job,start_cycle,cycle,cycle-start_cycle,WORDS,read_bytes,read_requests,write_bytes);
            repeat(4) begin
                @(negedge clk);
                assert(done_valid && !sa_ready && err_code==0) else $fatal(1,"Completion must remain stable while waiting");
            end
            done_ready=1;
            @(negedge clk); done_ready=0;
            repeat(5) @(negedge clk);
            assert(done_count==job && done_rises==job && !done_valid && sa_ready)
                else $fatal(1,"Each task must complete exactly once");
        end
        repeat(5) @(negedge clk);
        $display("LONG_COMPUTE_PASS cycles=%0d tasks=%0d done_handshakes=%0d done_rises=%0d",cycle,job,done_count,done_rises);
        $fclose(trace_fd);
        $finish;
    end
