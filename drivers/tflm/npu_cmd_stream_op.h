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

constexpr uint32_t kLayerConv2d = 1u;
constexpr uint32_t kLayerMaxPool2d = 2u;
constexpr uint32_t kLayerFullyConnected = 3u;
constexpr uint32_t kLayerSoftmax = 4u;

constexpr uint32_t kBufGraphIn = 0u;
constexpr uint32_t kBufScratch = 1u;
constexpr uint32_t kBufGraphOut = 2u;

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

static_assert(sizeof(NpuCmdStreamPlanHeader) == 16,
              "NpuCmdStreamPlanHeader size mismatch");
static_assert(sizeof(NpuCmdStreamLayerDesc) == 92,
              "NpuCmdStreamLayerDesc size mismatch");

// Standard TFLM custom op registration for "NPU_CMD_STREAM".
const TFLMRegistration* Register_NPU_CMD_STREAM();

}  // namespace npu_cmd_stream
}  // namespace tflite

#endif  // DRIVERS_TFLM_NPU_CMD_STREAM_OP_H_
