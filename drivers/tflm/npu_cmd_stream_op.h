/* SPDX-License-Identifier: Apache-2.0 */
#ifndef DRIVERS_TFLM_NPU_CMD_STREAM_OP_H_
#define DRIVERS_TFLM_NPU_CMD_STREAM_OP_H_

#include <stdint.h>

#include "tensorflow/lite/c/common.h"
#include "tensorflow/lite/micro/micro_common.h"

namespace tflite {
namespace npu_cmd_stream {

constexpr uint32_t kPlanMagic = 0x4E505543u;  // "NPUC"
constexpr uint32_t kPlanVersion = 1u;
constexpr uint32_t kPlanVersionV2 = 2u;

constexpr uint32_t kLayerConv2d = 1u;
constexpr uint32_t kLayerMaxPool2d = 2u;
constexpr uint32_t kLayerFullyConnected = 3u;
constexpr uint32_t kLayerSoftmax = 4u;

constexpr uint32_t kBufGraphIn = 0u;
constexpr uint32_t kBufScratch = 1u;
constexpr uint32_t kBufGraphOut = 2u;

// NPUC v2 relocation target kinds (0xF000_0000 Scratchpad needs no relocation).
constexpr uint8_t kRelocGraphIn = 0u;
constexpr uint8_t kRelocGraphOut = 1u;
constexpr uint8_t kRelocWeightsBlob = 2u;
constexpr uint8_t kRelocScratchArena = 3u;

constexpr uint32_t kV2FlagUnifiedSram = 1u << 0;
constexpr uint32_t kV2FlagRhsTilePacked = 1u << 1;

struct NpuCmdStreamPlanHeader {
  uint32_t magic;
  uint32_t version;
  uint32_t num_layers;
  uint32_t scratch_bytes;
};

struct NpuCmdStreamLayerDesc {
  uint32_t kind;
  uint32_t in_buf_kind;
  uint32_t in_off;
  uint32_t out_buf_kind;
  uint32_t out_off;
  uint32_t filter_off;
  uint32_t bias_off;
  uint32_t scale_off;
  uint16_t in_h;
  uint16_t in_w;
  uint16_t in_c;
  uint16_t out_c;
  uint16_t k_h;
  uint16_t k_w;
  uint16_t out_h;
  uint16_t out_w;
  uint16_t stride_h;
  uint16_t stride_w;
  uint16_t pad_top;
  uint16_t pad_left;
  int32_t in_zp;
  int32_t out_zp;
  int32_t filter_zp;
  int32_t act_min;
  int32_t act_max;
  float in_scale;
  float out_scale;
  float beta;
  uint32_t per_channel;
};

// NPUC v2 custom_options header (shares 16-byte prefix with v1 header).
struct NpuCmdStreamPlanHeaderV2 {
  uint32_t magic;
  uint32_t version;
  uint32_t num_layers;
  uint32_t scratch_bytes;
  uint32_t blob_header_off;
  uint32_t num_cmds;
  uint32_t num_relocs;
  uint32_t flags;
};

// NPUC v2 embedded header appended directly to the model's constant blob
// immediately followed by NpuCmdReloc[num_relocs] and uint64_t cmd_words[num_cmds].
struct NpuCmdStreamBlobHeaderV2 {
  uint32_t magic;
  uint32_t version;
  uint32_t num_layers;
  uint32_t num_cmds;
  uint32_t num_relocs;
  uint32_t reloc_off;
  uint32_t cmd_off;
  uint32_t scratch_bytes;
};

struct NpuCmdReloc {
  uint16_t cmd_idx;
  uint8_t target_kind;
  uint8_t reserved;
  uint32_t offset;
};

static_assert(sizeof(NpuCmdStreamPlanHeader) == 16,
              "NpuCmdStreamPlanHeader size mismatch");
static_assert(sizeof(NpuCmdStreamLayerDesc) == 92,
              "NpuCmdStreamLayerDesc size mismatch");
static_assert(sizeof(NpuCmdStreamPlanHeaderV2) == 32,
              "NpuCmdStreamPlanHeaderV2 size mismatch");
static_assert(sizeof(NpuCmdStreamBlobHeaderV2) == 32,
              "NpuCmdStreamBlobHeaderV2 size mismatch");
static_assert(sizeof(NpuCmdReloc) == 8, "NpuCmdReloc size mismatch");

// Standard TFLM custom op registration for "NPU_CMD_STREAM".
const TFLMRegistration* Register_NPU_CMD_STREAM();

// Opaque handle for bypassing MicroInterpreter::Invoke() dispatch overhead
// on single-op NPU_CMD_STREAM models while preserving a general fallback.
struct FastInvokeHandle {
  void* op_data;
};

// Inspects `model` and binds `handle` when subgraph 0 consists solely of a
// single prepared NPU_CMD_STREAM custom operator. Returns false for multi-op
// or non-matching models so callers fall back to interpreter.Invoke().
bool TryInitFastInvoke(const void* flatbuffer_model, FastInvokeHandle* handle);

// Executes a prepared single-op NPU_CMD_STREAM model directly.
TfLiteStatus FastInvoke(const FastInvokeHandle& handle);

}  // namespace npu_cmd_stream
}  // namespace tflite

#endif  // DRIVERS_TFLM_NPU_CMD_STREAM_OP_H_
