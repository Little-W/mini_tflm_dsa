#include "Vshared_storage_tb.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <deque>
#include <iostream>
#include <optional>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

using Word = std::array<std::uint32_t, 4>;
using Row = std::array<std::uint32_t, 16>;
constexpr unsigned TotalBanks = TEST_BANK_COUNT;
constexpr unsigned Depth = TEST_BANK_BYTES / 16;
constexpr unsigned Frames = 16;

static void require(bool condition, const std::string& message) {
    if (!condition) throw std::runtime_error(message);
}
template<class T> static Word get_word(const T& value) {
    Word result{}; for (unsigned i=0;i<4;++i) result[i]=value[i]; return result;
}
template<class T> static void put_word(T& target, const Word& value) {
    for (unsigned i=0;i<4;++i) target[i]=value[i];
}
template<class T> static Row get_row(const T& value) {
    Row result{}; for (unsigned i=0;i<16;++i) result[i]=value[i]; return result;
}
template<class T> static void put_row(T& target, const Row& value) {
    for (unsigned i=0;i<16;++i) target[i]=value[i];
}

struct Test {
    Vshared_storage_tb dut;
    std::mt19937 random{0x539b61aU};
    std::array<Word,TotalBanks*Depth> memory{};
    std::array<std::uint16_t,TotalBanks*Depth> known{};
    std::array<std::vector<Row>,Frames> frames{};
    std::deque<Row> pending_writes;
    std::vector<Row> old_rows, new_rows;
    unsigned ia_banks=1, ps_banks=TotalBanks-1, stride=32;
    unsigned active_id=0, captured=0, committed=0, prefetched=0, replayed=0;
    bool active=false, accepted=false, allow_fault=false;
    std::uint64_t cycles=0,commands=0,ia_reads=0,ia_writes=0,ps_reads=0,ps_writes=0;
    std::uint64_t masked_bytes=0,simultaneous=0,replayed_values=0,pressure_checks=0;
    std::uint64_t invalid_cases=0,reset_cases=0,inflight_resets=0,completed=0,write_rows=0;

    void clear_ports() {
        dut.cfg_valid=0;dut.ia_read_en=0;dut.ia_write_en=0;
        dut.direct_read_en=0;dut.direct_write_en=0;
        dut.frame_request=0;dut.frame_accept=0;dut.write_valid=0;
        dut.write_frame_end=0;dut.replay_trigger=0;
    }
    unsigned physical_ia(unsigned address) const {
        return (address%ia_banks)*Depth+address/ia_banks;
    }
    unsigned physical_ps(unsigned address) const {
        return (ia_banks+address/Depth)*Depth+address%Depth;
    }
    unsigned expected_ps_address(unsigned row,unsigned part) const {
        const std::uint64_t linear=(std::uint64_t(active_id)*stride+row)*4+part;
        return unsigned(linear%ps_banks)*Depth+unsigned(linear/ps_banks);
    }
    void tick() {
        dut.clk=0;dut.eval();
        std::array<std::optional<Word>,2> expected_ia;
        std::array<std::optional<Word>,4> expected_ps;
        if (active && !dut.direct_mode) {
            if (dut.frame_accept) {
                require(dut.frame_request && dut.frame_ready && !accepted,"invalid frame acceptance");
                accepted=true;
            }
            if (dut.commit_valid) {
                require(!pending_writes.empty(),"commit without captured input");
                const Row row=pending_writes.front();pending_writes.pop_front();
                require(get_row(dut.commit_data)==row,"committed row differs");
                require(dut.memory_write_en==15,"RAW32 commit must write four words");
                for(unsigned part=0;part<4;++part) {
                    require(dut.memory_write_addr[part]==expected_ps_address(committed,part),"commit address differs");
                    Word expected{};for(unsigned lane=0;lane<4;++lane) expected[lane]=row[part*4+lane];
                    require(get_word(dut.memory_write_data[part])==expected,"committed word differs");
                }
                ++committed;
            }
            if (dut.capture_valid) {
                require(accepted && captured<new_rows.size(),"unexpected captured row");
                const Row row=get_row(dut.write_data);
                require(row==new_rows[captured],"captured input differs");
                pending_writes.push_back(row);++captured;++write_rows;
            }
            if (dut.prefetch_fire) {
                require(prefetched<old_rows.size(),"unexpected frame read");
                require(dut.memory_read_en==15,"RAW32 read must request four words");
                for(unsigned part=0;part<4;++part)
                    require(dut.memory_read_addr[part]==expected_ps_address(prefetched,part),"prefetch address differs");
                ++prefetched;
            }
        }
        if (!allow_fault && !dut.cfg_valid) {
            for(unsigned port=0;port<2;++port) if((dut.ia_read_en>>port)&1U) {
                unsigned physical=physical_ia(dut.ia_read_addr[port]);
                require(physical<memory.size() && known[physical]==0xffff,"uninitialized IA read");
                expected_ia[port]=memory[physical];++ia_reads;
            }
            for(unsigned port=0;port<4;++port) if((dut.memory_read_en>>port)&1U) {
                unsigned physical=physical_ps(dut.memory_read_addr[port]);
                require(physical<memory.size() && known[physical]==0xffff,"uninitialized PS read");
                expected_ps[port]=memory[physical];++ps_reads;
            }
            for(unsigned port=0;port<2;++port) if((dut.ia_write_en>>port)&1U) {
                unsigned physical=physical_ia(dut.ia_write_addr[port]);
                require(physical<memory.size(),"IA write outside reference memory");
                Word value=get_word(dut.ia_write_data[port]);unsigned mask=dut.ia_write_mask[port];
                for(unsigned byte=0;byte<16;++byte) if((mask>>byte)&1U) {
                    auto bits=std::uint32_t(255)<<(8*(byte%4));
                    memory[physical][byte/4]=(memory[physical][byte/4]&~bits)|(value[byte/4]&bits);
                    ++masked_bytes;
                }
                known[physical]|=mask;++ia_writes;
            }
            for(unsigned port=0;port<4;++port) if((dut.memory_write_en>>port)&1U) {
                unsigned physical=physical_ps(dut.memory_write_addr[port]);
                require(physical<memory.size(),"PS write outside reference memory");
                memory[physical]=get_word(dut.memory_write_data[port]);known[physical]=0xffff;++ps_writes;
            }
            if ((dut.ia_read_en || dut.ia_write_en) && (dut.memory_read_en || dut.memory_write_en)) ++simultaneous;
        }
        dut.clk=1;dut.eval();++cycles;
        for(unsigned port=0;port<2;++port) if(expected_ia[port])
            require(get_word(dut.ia_read_data[port])==*expected_ia[port],"synchronous IA read differs");
        for(unsigned port=0;port<4;++port) if(expected_ps[port])
            require(get_word(dut.memory_read_data[port])==*expected_ps[port],"synchronous PS read differs");
        require(allow_fault || (!dut.memory_fault && !dut.capacity_fault),"unexpected memory or capacity fault");
        if(active && dut.replay_valid) {
            require(replayed<old_rows.size(),"unexpected replay row");
            require(get_row(dut.replay_data)==old_rows[replayed],"replayed INT32 row differs");
            ++replayed;replayed_values+=16;
        }
        if(active && dut.frame_complete) ++completed;
    }
    void reset() {
        clear_ports();dut.rst_n=0;dut.direct_mode=1;allow_fault=true;active=false;
        tick();tick();dut.rst_n=1;tick();tick();allow_fault=false;
        frames={};pending_writes.clear();old_rows.clear();new_rows.clear();
        memory={};known={};++reset_cases;
    }
    void configure(unsigned count,unsigned configured_stride=32) {
        ia_banks=count;ps_banks=TotalBanks-count;stride=configured_stride;
        require(ps_banks>=4,"test profile needs four PS banks");
        clear_ports();dut.direct_mode=1;dut.cfg_ia_banks=count;
        dut.cfg_pool_bank_words=Depth;dut.cfg_pool_bank_count=ps_banks;dut.cfg_directory_stride=stride;
        dut.cfg_valid=1;tick();dut.cfg_valid=0;tick();
        require(dut.configuration_ready,"storage configuration did not complete");
    }
    Row row() { Row value{};for(auto& lane:value)lane=random();return value; }
    void memory_checks() {
        for(unsigned banks : {1U,2U,4U}) {
            if(TotalBanks-banks<4)continue;
            reset();configure(banks);
            Word first{std::uint32_t(random()),std::uint32_t(random()),std::uint32_t(random()),std::uint32_t(random())};
            Word ps{std::uint32_t(random()),std::uint32_t(random()),std::uint32_t(random()),std::uint32_t(random())};
            dut.ia_write_en=1;dut.ia_write_addr[0]=0;dut.ia_write_mask[0]=0xffff;put_word(dut.ia_write_data[0],first);
            dut.direct_write_en=1;dut.direct_write_addr[0]=0;put_word(dut.direct_write_data[0],ps);tick();
            clear_ports();dut.ia_read_en=1;dut.ia_read_addr[0]=0;
            dut.direct_read_en=1;dut.direct_read_addr[0]=0;tick();clear_ports();
            Word second{std::uint32_t(random()),std::uint32_t(random()),std::uint32_t(random()),std::uint32_t(random())};
            dut.ia_write_en=1;dut.ia_write_addr[0]=0;dut.ia_write_mask[0]=0x5a5a;put_word(dut.ia_write_data[0],second);tick();
            clear_ports();dut.ia_read_en=1;dut.ia_read_addr[0]=0;tick();clear_ports();
        }
    }
    void frame(unsigned id,bool initial,bool final,unsigned count,bool force_raw) {
        require(!active && id<Frames && count<=stride,"invalid test frame");
        old_rows=initial ? std::vector<Row>{} : frames[id];
        require(initial || old_rows.size()==count,"reference frame length differs");
        new_rows.clear();if(!final)for(unsigned i=0;i<count;++i)new_rows.push_back(row());
        active=true;accepted=false;active_id=id;captured=committed=prefetched=replayed=0;
        pending_writes.clear();dut.direct_mode=0;dut.frame_id=id;dut.frame_rows=count;
        dut.frame_reserve_rows=count;dut.frame_word_cap=4;dut.frame_init=initial;dut.frame_final=final;
        dut.force_raw_i=force_raw;dut.frame_request=1;dut.eval();
        unsigned wait=0;while(!dut.frame_ready){tick();require(++wait<100,"frame admission timeout");}
        dut.frame_accept=1;tick();dut.frame_accept=0;dut.frame_request=0;
        require(accepted,"frame acceptance not observed");
        if(!initial) {
            for(unsigned i=0;i<10;++i)tick();
            dut.replay_trigger=1;tick();dut.replay_trigger=0;
            wait=0;while(replayed<count){tick();require(++wait<count+64,"replay timeout");}
        }
        if(!final)for(const Row& value:new_rows) {
            dut.write_valid=1;put_row(dut.write_data,value);tick();dut.write_valid=0;
        }
        const auto previous=completed;dut.write_frame_end=1;tick();dut.write_frame_end=0;
        wait=0;while(completed==previous){tick();require(++wait<count+128,"completion timeout");}
        require(pending_writes.empty() && captured==new_rows.size() && committed==new_rows.size(),"incomplete frame writes");
        require(replayed==old_rows.size() && prefetched==old_rows.size(),"incomplete frame replay");
        frames[id]=final ? std::vector<Row>{} : new_rows;
        require(bool((dut.frame_valid>>id)&1U)==!final,"frame validity differs");
        require(dut.frame_lengths[id]==frames[id].size(),"frame length differs");
        active=false;++commands;tick();
    }
    void store_checks() {
        for(unsigned banks : {1U,2U,4U}) {
            if(TotalBanks-banks<4)continue;
            reset();configure(banks);
            for(bool force : {false,true}) {
                frame(0,true,false,4,force);
                frame(0,false,false,4,force);
                frame(0,false,true,4,force);
            }
            frame(1,true,false,3,false);frame(1,false,true,3,false);
        }
    }
    void fault_checks() {
        reset();configure(1);allow_fault=true;
        dut.ia_read_en=1;dut.ia_read_addr[0]=Depth;tick();
        require(dut.memory_fault,"out-of-range IA request was not rejected");++invalid_cases;
        reset();configure(1);allow_fault=true;
        dut.cfg_ia_banks=3;dut.cfg_valid=1;tick();
        require(dut.memory_fault,"invalid bank allocation was not rejected");++invalid_cases;
        reset();configure(1);allow_fault=true;
        dut.ia_read_en=1;dut.ia_write_en=1;dut.ia_read_addr[0]=0;dut.ia_write_addr[0]=0;
        dut.ia_write_mask[0]=0xffff;tick();
        require(dut.memory_fault,"simultaneous IA read and write was not rejected");++invalid_cases;
        reset();configure(1);allow_fault=true;
        dut.direct_read_en=1;dut.direct_write_en=1;dut.direct_read_addr[0]=0;dut.direct_write_addr[0]=0;tick();
        require(dut.memory_fault,"simultaneous PS read and write was not rejected");++invalid_cases;
        reset();configure(1);allow_fault=true;dut.cfg_valid=1;dut.cfg_pool_bank_words=Depth+1;tick();dut.cfg_valid=0;tick();
        require(dut.capacity_fault,"invalid PS configuration was not rejected");++invalid_cases;
        reset();configure(1,std::max(32U,((TotalBanks-1)*Depth/4)/15+1));dut.direct_mode=0;dut.frame_request=1;dut.frame_id=15;
        dut.frame_rows=32;dut.frame_reserve_rows=32;dut.frame_word_cap=4;dut.frame_init=1;dut.frame_final=0;
        unsigned wait=0;while(!dut.frame_pressure){tick();require(++wait<100,"capacity pressure timeout");}
        require(!dut.frame_ready,"out-of-capacity frame was admitted");++pressure_checks;
        clear_ports();tick();reset();configure(1);frame(0,true,false,2,false);
        active=true;accepted=false;active_id=0;captured=committed=prefetched=replayed=0;
        pending_writes.clear();old_rows=frames[0];new_rows={row(),row()};
        dut.frame_request=1;dut.frame_id=0;dut.frame_rows=2;dut.frame_reserve_rows=2;
        dut.frame_word_cap=4;dut.frame_init=0;dut.frame_final=0;dut.force_raw_i=0;
        wait=0;dut.eval();while(!dut.frame_ready){tick();require(++wait<100,"reset test admission timeout");}
        dut.frame_accept=1;tick();dut.frame_accept=0;dut.frame_request=0;dut.replay_trigger=1;tick();
        require(accepted,"reset test did not accept frame");reset();++inflight_resets;
        configure(1);frame(0,true,false,2,false);frame(0,false,true,2,false);
    }
};

int main(int argc,char** argv) {
    Verilated::commandArgs(argc,argv);
    try {
        Test test;test.memory_checks();test.store_checks();test.fault_checks();
        require(test.commands && test.write_rows && test.replayed_values && test.ia_reads && test.ia_writes &&
                test.ps_reads && test.ps_writes && test.masked_bytes && test.simultaneous &&
                test.pressure_checks && test.invalid_cases==5 && test.reset_cases && test.inflight_resets,
                "required coverage is incomplete");
        std::cout<<"{\"passed\":true,\"storage\":\"raw32\",\"cycles\":"<<test.cycles
                 <<",\"commands\":"<<test.commands<<",\"write_rows\":"<<test.write_rows
                 <<",\"replayed_values\":"<<test.replayed_values<<",\"ia_reads\":"<<test.ia_reads
                 <<",\"ia_writes\":"<<test.ia_writes<<",\"ps_reads\":"<<test.ps_reads
                 <<",\"ps_writes\":"<<test.ps_writes<<",\"masked_bytes\":"<<test.masked_bytes
                 <<",\"simultaneous\":"<<test.simultaneous<<",\"pressure_checks\":"<<test.pressure_checks
                 <<",\"invalid_cases\":"<<test.invalid_cases<<",\"resets\":"<<test.reset_cases
                 <<",\"inflight_resets\":"<<test.inflight_resets<<"}\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
