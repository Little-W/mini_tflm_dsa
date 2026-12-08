// SPDX-License-Identifier: Apache-2.0
#define main original_vector_engine_main
#include "engine/main.cpp"
#undef main
#include "Vvector_engine_dma_top_vector_engine_dma_top.h"
#include "Vvector_engine_dma_top_vector_engine__pi6ee0415b.h"

int main(int argc,char** argv) {
  Verilated::commandArgs(argc,argv);
  try {
    Sim s;s.random_wait=false;s.response_delay_cycles=1000000;s.write_fault=true;
    constexpr int h=4,w=7,channels=9,kh=2,kw=3,oh=2,ow=3;
    std::vector<int16_t> input(h*w*channels,7);
    std::vector<int8_t> weights(kh*kw*channels,1);
    std::vector<int64_t> bias(channels,0);
    std::vector<int32_t> multiplier(channels,0x40000000),shift(channels,1);
    Config c=config(0);c[0]|=256;c[2]=0xffe;c[3]=0x20003;c[4]=0x60ffe;
    c[5]=0x30000;c[6]=0x40000;c[7]=0x50000;c[8]=0;c[9]=uint32_t(-17000);c[10]=17000;
    c[11]=h;c[12]=w;c[13]=channels;c[14]=kh;c[15]=kw;c[16]=oh;c[17]=ow;
    c[18]=c[19]=2;c[20]=c[21]=1;c[22]=0;c[23]=1;c[24]=0;
    s.put(c[2],input);s.put(c[3],weights);s.put(c[5],bias);s.put(c[6],multiplier);s.put(c[7],shift);
    s.ranges={{c[2],uint32_t(input.size()*sizeof(input[0]))},{c[3],uint32_t(weights.size())},
              {c[5],uint32_t(bias.size()*sizeof(bias[0]))},{c[6],uint32_t(multiplier.size()*sizeof(multiplier[0]))},
              {c[7],uint32_t(shift.size()*sizeof(shift[0]))}};
    s.output_base=c[4];s.output_size=oh*ow*channels*2;
    for(unsigned i=0;i<40;i++)s.top.config_words[i]=c[i];
    require(s.top.ready,"engine not ready");s.top.start=1;s.tick();s.top.start=0;
    auto* wrapper=s.top.__PVT__vector_engine_dma_top;auto* engine=wrapper->__PVT__engine;
    bool full_blocked=false,triggered=false,failed_seen=false,ready_seen=false,abort_seen=false;uint64_t blocked_cycle=0;
    for(unsigned n=0;n<50000;n++) {
      s.tick();
      const bool full=(engine->__PVT__input_ready>>engine->__PVT__win_rsp_tag)&1;
      const bool blocked=engine->__PVT__win_rsp_valid && !engine->__PVT__win_rsp_ready && full;
      if(blocked && !full_blocked){full_blocked=true;blocked_cycle=s.cycles;
        std::printf("TARGET_FULL_BLOCKED cycle=%llu tag=%u ready_bitmap=%u pending_b=%zu\n",
          (unsigned long long)s.cycles,engine->__PVT__win_rsp_tag,engine->__PVT__input_ready,s.responses.size());}
      if(blocked && !triggered && !s.responses.empty() && s.responses.front()==2){
        s.response_ready_cycle=0;triggered=true;
        std::printf("RELEASE_ERROR_RESPONSE cycle=%llu\n",(unsigned long long)s.cycles);
      }
      if(triggered && wrapper->__PVT__sim_abort_pending){
        if(!abort_seen)std::printf("ABORT_PENDING cycle=%llu\n",(unsigned long long)s.cycles);
        abort_seen=true;
        if(!failed_seen && engine->__PVT__state_failed)std::printf("ENGINE_FAILED cycle=%llu\n",(unsigned long long)s.cycles);
        failed_seen|=engine->__PVT__state_failed;
        if(!ready_seen && engine->__PVT__win_rsp_valid && engine->__PVT__win_rsp_ready)
          std::printf("WINDOW_READY cycle=%llu\n",(unsigned long long)s.cycles);
        ready_seen|=engine->__PVT__win_rsp_valid && engine->__PVT__win_rsp_ready;
        if(failed_seen && ready_seen && !wrapper->__PVT__win_busy && s.top.done_valid &&
           s.reads.empty() && s.writes.empty() && s.responses.empty() && !s.rhold && !s.bhold){
          std::printf("ABORT_FAILED_READY_DRAIN_PASS blocked_cycle=%llu end_cycle=%llu error=%u\n",
            (unsigned long long)blocked_cycle,(unsigned long long)s.cycles,s.top.error);s.top.final();return 0;
        }
      }
      if(s.top.done_valid && !triggered)break;
    }
    std::printf("ABORT_FAILED_READY_NOT_OBSERVED blocked=%d injected=%d abort=%d failed=%d ready=%d win_busy=%u done=%u cycles=%llu\n",
      int(full_blocked),int(triggered),int(abort_seen),int(failed_seen),int(ready_seen),wrapper->__PVT__win_busy,s.top.done_valid,
      (unsigned long long)s.cycles);
    s.top.final();return 2;
  } catch(const std::exception& e) {std::fprintf(stderr,"TEST_ERROR %s\n",e.what());return 1;}
}
