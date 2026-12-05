// SPDX-License-Identifier: Apache-2.0
#include "Vwindow_error_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <random>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

#ifndef TEST_BUS_WIDTH
#define TEST_BUS_WIDTH 32
#endif
static constexpr unsigned BUS_BYTES=TEST_BUS_WIDTH/8;

static void require(bool value, const std::string &message) {
  if (!value) throw std::runtime_error(message);
}
struct Range { uint32_t base, bytes; };
struct Burst { uint32_t address, remaining, bytes; };
using Config=std::array<uint32_t,40>;

class Simulation {
 public:
  Vwindow_error_top dut;
  std::vector<uint8_t> memory=std::vector<uint8_t>(1<<20,0x5a);
  std::vector<Range> readable_ranges;
  std::deque<Burst> reads, writes;
  unsigned responses=0;
  bool random_wait=false, rhold=false, bhold=false;
  unsigned write_stall_remaining=0;
  bool ar_stalled=false, aw_stalled=false, w_stalled=false;
  std::tuple<uint32_t,uint32_t,uint32_t> old_ar,old_aw;
  std::tuple<uint64_t,uint32_t,uint32_t> old_w;
  std::mt19937 random{20261116};
  uint32_t output_base=0, output_bytes=32;
  uint64_t cycles=0, aw_count=0, b_count=0, written_bytes=0;

  bool available() { return !random_wait || random()%4!=0; }
  bool readable(uint32_t address) const {
    for (auto range:readable_ranges)
      if (address>=range.base && uint64_t(address)<uint64_t(range.base)+range.bytes) return true;
    return false;
  }
  bool empty() const {
    return reads.empty() && writes.empty() && !responses && !rhold && !bhold;
  }
  void tick() {
    dut.clk=0;
    dut.m_axi_arready=reads.size()<8 && available();
    if (dut.m_axi_awvalid && write_stall_remaining) --write_stall_remaining;
    dut.m_axi_awready=writes.size()<8 && !write_stall_remaining && available();
    dut.m_axi_wready=!writes.empty() && available();
    if (!rhold && !reads.empty() && available()) {
      auto burst=reads.front(); uint64_t word=0;
      for (unsigned i=0;i<burst.bytes;i++)
        word|=uint64_t(memory.at(burst.address+i))<<(((burst.address+i)&(BUS_BYTES-1))*8);
      dut.m_axi_rdata=word; dut.m_axi_rresp=0;
      dut.m_axi_rlast=burst.remaining==1; rhold=true;
    }
    dut.m_axi_rvalid=rhold;
    if (!bhold && responses && available()) { dut.m_axi_bresp=0; bhold=true; }
    dut.m_axi_bvalid=bhold;
    dut.eval();
    auto ar=std::make_tuple(uint32_t(dut.m_axi_araddr),uint32_t(dut.m_axi_arlen),uint32_t(dut.m_axi_arsize));
    auto aw=std::make_tuple(uint32_t(dut.m_axi_awaddr),uint32_t(dut.m_axi_awlen),uint32_t(dut.m_axi_awsize));
    auto wd=std::make_tuple(uint64_t(dut.m_axi_wdata),uint32_t(dut.m_axi_wstrb),uint32_t(dut.m_axi_wlast));
    if (dut.rst_n) {
      if (ar_stalled) require(dut.m_axi_arvalid && ar==old_ar,"AR changed under backpressure");
      if (aw_stalled) require(dut.m_axi_awvalid && aw==old_aw,"AW changed under backpressure");
      if (w_stalled) require(dut.m_axi_wvalid && wd==old_w,"W changed under backpressure");
    }
    ar_stalled=dut.m_axi_arvalid && !dut.m_axi_arready; old_ar=ar;
    aw_stalled=dut.m_axi_awvalid && !dut.m_axi_awready; old_aw=aw;
    w_stalled=dut.m_axi_wvalid && !dut.m_axi_wready; old_w=wd;
    if (dut.m_axi_rvalid && dut.m_axi_rready) {
      require(!reads.empty(),"R without AR");
      auto &burst=reads.front(); burst.address+=burst.bytes;
      if (--burst.remaining==0) reads.pop_front();
      rhold=false;
    }
    if (dut.m_axi_bvalid && dut.m_axi_bready) { --responses; bhold=false; ++b_count; }
    if (dut.m_axi_arvalid && dut.m_axi_arready) {
      uint32_t address=dut.m_axi_araddr, count=dut.m_axi_arlen+1, bytes=1u<<dut.m_axi_arsize;
      require(dut.m_axi_arburst==1 && bytes<=BUS_BYTES && address%bytes==0,"invalid read descriptor");
      require((address&4095)+count*bytes<=4096,"AR crosses 4 KiB");
      for (uint32_t i=0;i<count*bytes;i++) require(readable(address+i),"read outside input or parameters");
      reads.push_back({address,count,bytes});
    }
    if (dut.m_axi_awvalid && dut.m_axi_awready) {
      uint32_t address=dut.m_axi_awaddr, count=dut.m_axi_awlen+1, bytes=1u<<dut.m_axi_awsize;
      require(dut.m_axi_awburst==1 && bytes==BUS_BYTES && address%BUS_BYTES==0,"invalid write descriptor");
      require((address&4095)+count*bytes<=4096,"AW crosses 4 KiB");
      writes.push_back({address,count,bytes}); ++aw_count;
    }
    if (dut.m_axi_wvalid && dut.m_axi_wready) {
      require(!writes.empty(),"W without AW"); auto &burst=writes.front();
      require(bool(dut.m_axi_wlast)==(burst.remaining==1),"incorrect WLAST");
      for (unsigned i=0;i<BUS_BYTES;i++) if (dut.m_axi_wstrb&(1u<<i)) {
        uint32_t address=burst.address+i;
        require(address>=output_base && uint64_t(address)<uint64_t(output_base)+output_bytes,"write outside output");
        memory.at(address)=uint8_t(uint64_t(dut.m_axi_wdata)>>(8*i)); ++written_bytes;
      }
      burst.address+=BUS_BYTES;
      if (--burst.remaining==0) { writes.pop_front(); ++responses; }
    }
    dut.clk=1; dut.eval(); Verilated::timeInc(1); ++cycles;
    dut.clk=0; dut.eval();
  }
  Simulation() {
    dut.rst_n=0; dut.start=0; dut.done_ready=0; dut.inject_fault=0; dut.inject_inflight=0;
    dut.inject_early=0;
    dut.stress_quant_backpressure=0;
    for (unsigned i=0;i<40;i++) dut.config_words[i]=0;
    for (unsigned i=0;i<4;i++) tick();
    dut.rst_n=1; tick();
  }
  void store32(uint32_t address,int32_t value) {
    for (unsigned i=0;i<4;i++) memory.at(address+i)=uint8_t(uint32_t(value)>>(8*i));
  }
  void execute(const Config &config,bool fault,unsigned expected_windows=2) {
    require(dut.ready && empty(),"task begins before idle");
    auto start_aw=aw_count, start_b=b_count, start_bytes=written_bytes, start_cycles=cycles;
    for (unsigned i=0;i<40;i++) dut.config_words[i]=config[i];
    dut.inject_fault=fault; dut.start=1; tick(); dut.start=0;
    while (!dut.done_valid && cycles-start_cycles<100000) tick();
    require(dut.done_valid,"task did not complete");
    require(dut.error==(fault ? 2 : 0),"unexpected task status="+std::to_string(dut.error)+
            " injected="+std::to_string(dut.injected_errors)+" early="+std::to_string(dut.early_fault_events));
    require(dut.injected_errors==(fault ? 1u : 0u),"terminal error was not scheduled exactly once");
    if (!dut.inject_early)
      require(dut.write_launches_in_failed==(fault && !dut.inject_inflight ? 1u : 0u),"unexpected write launch in FAILED");
    require(dut.window_requests==dut.window_completions &&
            (dut.inject_early || dut.window_requests==expected_windows),"window descriptors did not drain");
    require(empty() && dut.dma_idle && dut.write_idle && dut.shared_quant_idle,"completion before AXI and quantization drain");
    require(aw_count-start_aw==b_count-start_b,"write responses did not drain");
    if (!dut.inject_early)
      require(written_bytes-start_bytes==(fault ? (dut.inject_inflight ? 0u : 16u) : expected_windows*16u),"unexpected output byte count");
    for (unsigned i=0;i<32;i++) {
      require(!dut.m_axi_arvalid && !dut.m_axi_awvalid && !dut.m_axi_wvalid,"transaction after completion");
      tick();
      require(dut.done_valid && dut.error==(fault ? 2 : 0) && empty(),"completion did not remain idle");
    }
    dut.done_ready=1; tick(); dut.done_ready=0; dut.inject_fault=0; tick();
    require(dut.ready && empty(),"engine did not return to idle");
  }
};

static int8_t quantize(int32_t value) {
  uint32_t magnitude=value<0 ? uint32_t(-int64_t(value)) : uint32_t(value);
  uint32_t rounded=magnitude>>5, remainder=magnitude&31;
  if (remainder>16 || (remainder==16 && (rounded&1))) ++rounded;
  int32_t result=value<0 ? -int32_t(rounded) : int32_t(rounded);
  return int8_t(std::max(-128,std::min(127,result)));
}

int main(int argc,char **argv) {
  Verilated::commandArgs(argc,argv);
  try {
    unsigned cases=0;
    Simulation simulation;
    for (unsigned inflight=0;inflight<(simulation.dut.shared_quant_enabled ? 2u : 1u);inflight++) {
    simulation.dut.inject_inflight=inflight;
    for (unsigned random_wait=0;random_wait<2;random_wait++) {
      simulation.random_wait=random_wait;
      for (unsigned offset=0;offset<BUS_BYTES;offset++) {
        Config config{};
        config[0]=0; config[2]=0x1ffb; config[3]=0x10003; config[4]=0x61000-BUS_BYTES+offset;
        config[5]=0x20000; config[6]=0x30000; config[7]=0x40000;
        config[9]=uint32_t(-128); config[10]=127;
        config[11]=config[14]=config[15]=config[16]=1;
        config[12]=config[17]=2; config[13]=16;
        config[18]=config[19]=config[20]=config[21]=1;
        simulation.output_base=config[4];
        simulation.readable_ranges={{config[2],32},{config[3],16},{config[5],64},{config[6],64},{config[7],64}};
        std::fill(simulation.memory.begin(),simulation.memory.end(),0x5a);
        std::array<int8_t,32> expected_output{};
        for (unsigned channel=0;channel<16;channel++) {
          int8_t weight=int(channel%9)-4;
          simulation.memory[config[3]+channel]=uint8_t(weight);
          int32_t bias=int32_t(channel*7)-40;
          simulation.store32(config[5]+4*channel,bias);
          simulation.store32(config[6]+4*channel,0x40000000);
          simulation.store32(config[7]+4*channel,-4);
          for (unsigned position=0;position<2;position++) {
            int8_t input=int((position*16+channel)%43)-21;
            simulation.memory[config[2]+position*16+channel]=uint8_t(input);
            expected_output[position*16+channel]=quantize(int32_t(input)*weight+bias);
          }
        }
        auto expected=simulation.memory;
        if (!inflight) for (unsigned i=0;i<16;i++) expected[config[4]+i]=uint8_t(expected_output[i]);
        simulation.execute(config,true);
        require(simulation.memory==expected,"error task altered an unexpected byte");
        ++cases;
        for (unsigned i=0;i<32;i++) expected[config[4]+i]=uint8_t(expected_output[i]);
        simulation.execute(config,false);
        require(simulation.memory==expected,"recovery task output or surrounding memory differs");
        ++cases;
        std::printf("CASE offset=%u random=%u inflight=%u fault_and_recovery=pass\n",offset,random_wait,inflight);
      }
    }
    }
    {
      Config config{};
      config[2]=0x22000; config[3]=0x10003; config[4]=0x62000;
      config[5]=0x20000; config[6]=0x30000; config[7]=0x40000;
      config[9]=uint32_t(-128); config[10]=127;
      config[11]=config[14]=config[15]=config[16]=1;
      config[12]=config[17]=12; config[13]=16;
      config[18]=config[19]=config[20]=config[21]=1;
      simulation.dut.inject_inflight=0;
      simulation.random_wait=true;
      simulation.output_base=config[4]; simulation.output_bytes=12*16;
      simulation.readable_ranges={{config[2],12*16},{config[3],16},{config[5],64},{config[6],64},{config[7],64}};
      std::fill(simulation.memory.begin(),simulation.memory.end(),0x5a);
      auto expected=simulation.memory;
      for (unsigned channel=0;channel<16;channel++) {
        int8_t weight=int(channel%9)-4;
        simulation.memory[config[3]+channel]=uint8_t(weight);
        int32_t bias=int32_t(channel*7)-40;
        simulation.store32(config[5]+4*channel,bias);
        simulation.store32(config[6]+4*channel,0x40000000);
        simulation.store32(config[7]+4*channel,-4);
        for (unsigned position=0;position<12;position++) {
          int8_t input=int((position*16+channel)%43)-21;
          simulation.memory[config[2]+position*16+channel]=uint8_t(input);
        }
      }
      expected=simulation.memory;
      for (unsigned position=0;position<12;position++) for (unsigned channel=0;channel<16;channel++) {
        int8_t input=int((position*16+channel)%43)-21, weight=int(channel%9)-4;
        expected[config[4]+position*16+channel]=uint8_t(quantize(int32_t(input)*weight+int32_t(channel*7)-40));
      }
      auto before_fault=simulation.memory;
      simulation.dut.stress_quant_backpressure=1;
      simulation.dut.inject_early=1;
      simulation.write_stall_remaining=300;
      simulation.execute(config,true);
      require(simulation.dut.early_fault_events==1,"early reservation error was not injected");
      require(simulation.memory==before_fault,"early error changed memory before recovery");
      simulation.dut.inject_early=0;
      simulation.write_stall_remaining=300;
      simulation.execute(config,false,12);
      require(simulation.memory==expected,"multi-window output or surrounding memory differs");
      std::printf("WINDOW_REUSE_COUNTS requests=%u slots=%u,%u,%u,%u early=%u owned=%u held=%u blocked=%u protected=%u\n",
        simulation.dut.window_requests,simulation.dut.slot_requests[0],simulation.dut.slot_requests[1],
        simulation.dut.slot_requests[2],simulation.dut.slot_requests[3],simulation.dut.early_requests,
        simulation.dut.owned_pending_cycles,simulation.dut.held_responses,simulation.dut.blocked_requests,
        simulation.dut.protected_responses);
      for (unsigned slot=0;slot<(simulation.dut.pe_count>=16 ? 4u : 2u);slot++)
        require(simulation.dut.slot_requests[slot]>=2,"input slot was not reused");
      require(simulation.dut.early_requests>0 && simulation.dut.owned_pending_cycles>0 &&
              simulation.dut.held_responses>0 && simulation.dut.blocked_requests>0 &&
              simulation.dut.protected_responses>0,"window ownership conditions were not exercised");
      std::printf("WINDOW_REUSE_PASS\n");
      std::printf("WINDOW_EARLY_ERROR_RECOVERY_PASS\n");
    }
    std::printf("WINDOW_ERROR_PASS cases=%u injected_errors=%u recovery_tasks=%u\n",cases,cases/2,cases/2);
    return 0;
  } catch (const std::exception &error) {
    std::fprintf(stderr,"WINDOW_ERROR_FAIL %s\n",error.what());
    return 1;
  }
}
