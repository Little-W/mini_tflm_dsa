// SPDX-License-Identifier: Apache-2.0
#include "Vwindow_dma_top.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <stdexcept>
#include <string>
#include <vector>

#ifndef S16_COALESCE
#error S16_COALESCE must select the response mode
#endif

static void check(bool condition, const std::string& message) {
  if (!condition) throw std::runtime_error(message);
}

struct Read { uint32_t address, left, size; };
struct Response {
  uint32_t tag, col, mask;
  bool last, error;
  std::array<int16_t, 8> data;
  bool operator==(const Response&) const = default;
};

class Simulation {
 public:
  static constexpr uint32_t base = 0x1006;
  const std::array<int16_t, 6> values = {-32768, -1234, -1, 0, 1234, 32767};
  Vwindow_dma_top top;
  std::array<uint8_t, 0x2000> memory{};
  std::deque<Read> reads;
  std::vector<Response> responses;
  bool held_read = false, inject_second_error = false, error_injected = false;
  bool stalled = false;
  Response stalled_response{};
  unsigned frontend_segments = 0, second_word_reads = 0;

  Simulation() {
    for (unsigned i = 0; i < values.size(); ++i) {
      const uint16_t value = uint16_t(values[i]);
      memory[base + 2*i] = uint8_t(value);
      memory[base + 2*i + 1] = uint8_t(value >> 8);
    }
    top.rst_n = 0;
    top.rsp_ready = 1;
    for (int i = 0; i < 4; ++i) tick();
    top.rst_n = 1;
    tick();
  }

  Response response() const {
    Response result{top.rsp_tag, top.rsp_col, top.rsp_mask,
                    bool(top.rsp_last), bool(top.rsp_error), {}};
    for (unsigned i = 0; i < 8; ++i) result.data[i] = int16_t(top.rsp_data[i]);
    return result;
  }

  bool tick() {
    top.clk = 0;
    top.arready = 1;
    if (!held_read && !reads.empty()) {
      const auto r = reads.front();
      check(r.address + r.size <= memory.size(), "read outside memory model");
      uint64_t data = 0;
      for (unsigned i = 0; i < r.size; ++i)
        data |= uint64_t(memory[r.address+i]) << (8*((r.address+i)&7));
      const bool second = r.address <= base+2 && base+2 < r.address+r.size;
      top.rdata = data;
      top.rlast = r.left == 1;
      top.rresp = inject_second_error && second && !error_injected ? 2 : 0;
      if (top.rresp) error_injected = true;
      if (second) ++second_word_reads;
      held_read = true;
    }
    top.rvalid = held_read;
    top.eval();
    if (top.rst_n && !top.i_abort) {
      if (stalled) check(top.rsp_valid && response() == stalled_response,
                         "response changed while stalled");
      stalled = top.rsp_valid && !top.rsp_ready;
      if (stalled) stalled_response = response();
      if (top.frontend_valid && top.frontend_ready) ++frontend_segments;
      if (top.rsp_valid && top.rsp_ready) responses.push_back(response());
    } else {
      stalled = false;
    }
    const bool request = top.req_valid && top.req_ready;
    const bool read = top.rvalid && top.rready;
    const bool address = top.arvalid && top.arready;
    if (read) {
      auto& r = reads.front();
      r.address += r.size;
      if (--r.left == 0) reads.pop_front();
      held_read = false;
    }
    if (address) {
      const unsigned size = 1u << top.arsize;
      check(size <= 8 && top.araddr % size == 0, "invalid AXI beat size or address");
      check((top.araddr & 4095) + (top.arlen+1)*size <= 4096, "AXI burst crosses page");
      reads.push_back({top.araddr, unsigned(top.arlen)+1, size});
    }
    top.clk = 1; top.eval(); Verilated::timeInc(1);
    top.clk = 0; top.eval();
    return request;
  }

  template<class Predicate> void until(Predicate predicate, const char* message) {
    for (unsigned i = 0; i < 100000; ++i) {
      top.eval();
      if (predicate()) return;
      tick();
    }
    throw std::runtime_error(message);
  }

  void configure() {
    until([&]{ return top.cfg_ready && reads.empty() && !held_read; }, "configuration not ready");
    const std::array<uint32_t, 16> cfg = {base,1,1,6,1,1,1,1,1,1,0,0,0,0,0,2};
    for (unsigned i = 0; i < cfg.size(); ++i) top.config_words[i] = cfg[i];
    top.cfg_valid = 1; tick(); top.cfg_valid = 0;
    until([&]{ return top.cfg_ready; }, "configuration did not complete");
  }

  void request(unsigned tag) {
    top.req_p0 = 0; top.req_q0 = 0; top.req_cols = 6; top.req_tag = tag;
    top.req_valid = 1;
    for (unsigned i = 0; i < 100000; ++i) {
      if (tick()) { top.req_valid = 0; return; }
    }
    throw std::runtime_error("window request timeout");
  }

  void check_responses(unsigned tag, bool expect_error) {
    unsigned count = 0, data_beats = 0, errors = 0;
    for (const auto& r : responses) {
      check(r.tag == tag, "window tag or response ordering differs");
      if (r.error) {
        check(expect_error && r.last && r.mask == 0, "invalid error response");
        ++errors;
        continue;
      }
      check(r.col == count, "response column differs");
      unsigned lanes = 0;
      while (lanes < 8 && (r.mask & (1u << lanes))) ++lanes;
      check(lanes && r.mask == ((1u << lanes)-1), "response mask differs");
      for (unsigned i = 0; i < lanes; ++i) {
        check(count < values.size() && r.data[i] == values[count], "window data differs");
        ++count;
      }
      ++data_beats;
      check(!r.last || (!expect_error && count == values.size()), "unexpected last response");
    }
    if (expect_error) {
      check(errors == 1 && responses.back().error, "missing terminal second-word error");
    } else {
      check(errors == 0 && count == values.size() && responses.back().last, "incomplete window");
      if (S16_COALESCE) check(data_beats == 1 && responses.front().mask == 0x3f, "merged response differs");
      else check(data_beats >= 2 && responses.front().mask == 1, "split response differs");
    }
  }

  void normal_with_backpressure(unsigned tag) {
    responses.clear(); frontend_segments = 0; second_word_reads = 0;
    request(tag);
    until([&]{ return frontend_segments >= 1; }, "first frontend segment missing");
    top.rsp_ready = 0;
    until([&]{ return top.rsp_valid; }, "stalled response missing");
    for (unsigned i = 0; i < 12; ++i) tick();
    top.rsp_ready = 1;
    until([&]{ return !responses.empty() && responses.back().last; }, "window completion timeout");
    check(frontend_segments >= 2 && second_word_reads > 0, "cross-word transfer not observed");
    check_responses(tag, false);
  }

  void second_word_error() {
    responses.clear(); frontend_segments = 0; second_word_reads = 0;
    inject_second_error = true; error_injected = false;
    request(2);
    until([&]{ return !responses.empty() && responses.back().last; }, "error response timeout");
    check(error_injected && second_word_reads, "second-word error was not injected");
    check_responses(2, true);
    inject_second_error = false;
  }

  void abort_and_recover() {
    responses.clear(); frontend_segments = 0;
    top.rsp_ready = 1;
    request(1);
    until([&]{ return frontend_segments >= 1; }, "abort did not reach first segment");
    top.rsp_ready = 0;
    top.i_abort = 1; tick(); top.i_abort = 0;
    top.rsp_ready = 1;
    responses.clear();
    until([&]{ return !top.busy && !top.read_busy && reads.empty() && !held_read; }, "abort did not drain");
    for (unsigned i = 0; i < 8; ++i) tick();
    for (const auto& response : responses)
      check(response.tag == 1, "abort drain returned an unexpected tag");
    check(responses.empty() || responses.back().last, "abort drain did not finish the accepted window");
    configure();
    normal_with_backpressure(3);
  }
};

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  try {
    Simulation s;
    s.configure(); s.normal_with_backpressure(0);
    s.configure(); s.second_word_error();
    s.configure(); s.normal_with_backpressure(1);
    s.configure(); s.abort_and_recover();
    std::printf("CROSS_WORD_PASS coalesce=%d bus_width=64 lanes=8 channels=6\n", S16_COALESCE);
    return 0;
  } catch (const std::exception& error) {
    std::fprintf(stderr, "CROSS_WORD_FAIL %s\n", error.what());
    return 1;
  }
}
