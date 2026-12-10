// SPDX-License-Identifier: Apache-2.0
#include "tflm_bridge.h"

#include <algorithm>
#include <cstring>
#include <new>

#include "dsa_prepared.h"
#include "dsa_schedule.h"
#include "dsa_softmax.h"
#include "tensorflow/lite/c/common.h"
#include "tensorflow/lite/kernels/internal/quantization_util.h"
#include "tensorflow/lite/kernels/internal/types.h"
#include "tensorflow/lite/micro/kernels/softmax_vce.h"
#include "tensorflow/lite/micro/micro_interpreter.h"
#include "tensorflow/lite/micro/micro_mutable_op_resolver.h"
#include "tensorflow/lite/micro/system_setup.h"
#include "tensorflow/lite/schema/schema_generated.h"

extern "C" {
#ifndef FULL_NETWORK_ARENA_BYTES
#define FULL_NETWORK_ARENA_BYTES (224u * 1024u)
#endif
alignas(16) uint8_t full_network_arena[FULL_NETWORK_ARENA_BYTES];
}

namespace {
constexpr size_t kHeadArenaBytes = 32u * 1024u;
constexpr size_t kBackboneArenaBytes = FULL_NETWORK_ARENA_BYTES - kHeadArenaBytes;
constexpr uint32_t kMaxClasses = 16u;
constexpr uint32_t kMaxBatchTile = 16u;
constexpr uint32_t kPlanCacheSlots = 4u;

alignas(tflite::MicroInterpreter) uint8_t backbone_interpreter_storage[
    sizeof(tflite::MicroInterpreter)];

tflite::MicroMutableOpResolver<7> resolver;
tflite::MicroInterpreter* backbone_interpreter;
const tflite::Model* head_model;
const tflite::Model* backbone_model;
bool resolver_ready;
int resolver_status;

uint32_t active_input_bytes = 64u;
uint32_t active_feature_bytes = 64u;
uint32_t active_class_count = 10u;

struct DirectHeadPlan {
  bool valid;
  uint32_t filter_base;
  uint32_t bias_base;
  uint32_t per_channel;
  int32_t input_offset;
  int32_t filter_offset;
  int32_t output_offset;
  int32_t multiplier;
  int32_t shift;
  int32_t activation_min;
  int32_t activation_max;
  dsa_softmax_plan_t softmax_plan;
  struct {
    uint32_t rows;
    dsa_prepared_t prepared;
  } fc_cache[kPlanCacheSlots];
  uint32_t next_slot;
};

DirectHeadPlan direct_head;
alignas(4) int32_t head_pc_mult[kMaxClasses];
alignas(4) int32_t head_pc_shift[kMaxClasses];
alignas(4) int32_t head_softmax_lut[DSA_SOFTMAX_LUT_ENTRIES];
alignas(16) int8_t head_fc_logits[kMaxBatchTile * kMaxClasses];

int EnsureResolver() {
  if (!resolver_ready) {
    resolver_status = (resolver.AddFullyConnected() == kTfLiteOk &&
                       resolver.AddSoftmax() == kTfLiteOk &&
                       resolver.AddConv2D() == kTfLiteOk &&
                       resolver.AddDepthwiseConv2D() == kTfLiteOk &&
                       resolver.AddAveragePool2D() == kTfLiteOk &&
                       resolver.AddReshape() == kTfLiteOk &&
                       resolver.AddAdd() == kTfLiteOk)
                          ? 0
                          : -1;
    resolver_ready = true;
  }
  return resolver_status;
}

bool IsClassifierHeadModel(const tflite::Model* candidate,
                           uint32_t feature_bytes, uint32_t class_count) {
  if (!candidate || candidate->version() != TFLITE_SCHEMA_VERSION ||
      !candidate->subgraphs() || candidate->subgraphs()->size() != 1) {
    return false;
  }
  const auto* graph = candidate->subgraphs()->Get(0);
  if (!graph || !graph->operators() || graph->operators()->size() != 2 ||
      !graph->tensors()) {
    return false;
  }
  const auto* fc = graph->operators()->Get(0);
  if (!fc || !fc->inputs() || fc->inputs()->size() != 3 ||
      !fc->outputs() || fc->outputs()->size() != 1) {
    return false;
  }
  const int filter_index = fc->inputs()->Get(1);
  if (filter_index < 0 ||
      static_cast<uint32_t>(filter_index) >= graph->tensors()->size()) {
    return false;
  }
  const auto* filter = graph->tensors()->Get(filter_index);
  if (!filter || filter->type() != tflite::TensorType_INT8 ||
      !filter->shape() || filter->shape()->size() != 2 ||
      static_cast<uint32_t>(filter->shape()->Get(0)) != class_count ||
      static_cast<uint32_t>(filter->shape()->Get(1)) != feature_bytes ||
      filter->buffer() >= candidate->buffers()->size()) {
    return false;
  }
  const auto* buffer = candidate->buffers()->Get(filter->buffer());
  return buffer && buffer->data() &&
         buffer->data()->size() == feature_bytes * class_count;
}

int PrepareDirectHead() {
  std::memset(&direct_head, 0, sizeof(direct_head));
  if (!head_model || active_class_count == 0u ||
      active_class_count > kMaxClasses) {
    return -1;
  }
  const auto* graph = head_model->subgraphs()->Get(0);
  const auto* fc = graph->operators()->Get(0);
  const auto* sm = graph->operators()->Get(1);
  if (!fc || !sm) return -2;

  const auto* in_t = graph->tensors()->Get(fc->inputs()->Get(0));
  const auto* flt_t = graph->tensors()->Get(fc->inputs()->Get(1));
  const int bias_idx = fc->inputs()->Get(2);
  const auto* out_t = graph->tensors()->Get(fc->outputs()->Get(0));
  if (!in_t || !flt_t || !out_t || !in_t->quantization() ||
      !flt_t->quantization() || !out_t->quantization() ||
      !in_t->quantization()->scale() || !in_t->quantization()->zero_point() ||
      !flt_t->quantization()->scale() || !flt_t->quantization()->zero_point() ||
      !out_t->quantization()->scale() || !out_t->quantization()->zero_point()) {
    return -3;
  }

  const auto* flt_buf = head_model->buffers()->Get(flt_t->buffer());
  if (!flt_buf || !flt_buf->data()) return -4;
  direct_head.filter_base =
      static_cast<uint32_t>(reinterpret_cast<uintptr_t>(flt_buf->data()->Data()));

  if (bias_idx >= 0 &&
      static_cast<uint32_t>(bias_idx) < graph->tensors()->size()) {
    const auto* bias_t = graph->tensors()->Get(bias_idx);
    if (bias_t && bias_t->buffer() < head_model->buffers()->size()) {
      const auto* bias_buf = head_model->buffers()->Get(bias_t->buffer());
      if (bias_buf && bias_buf->data() &&
          bias_buf->data()->size() == active_class_count * sizeof(int32_t)) {
        direct_head.bias_base = static_cast<uint32_t>(
            reinterpret_cast<uintptr_t>(bias_buf->data()->Data()));
      }
    }
  }

  const double in_scale = static_cast<double>(in_t->quantization()->scale()->Get(0));
  const int32_t in_zp = static_cast<int32_t>(in_t->quantization()->zero_point()->Get(0));
  const int32_t flt_zp = static_cast<int32_t>(flt_t->quantization()->zero_point()->Get(0));
  const double out_scale = static_cast<double>(out_t->quantization()->scale()->Get(0));
  const int32_t out_zp = static_cast<int32_t>(out_t->quantization()->zero_point()->Get(0));

  direct_head.input_offset = -in_zp;
  direct_head.filter_offset = -flt_zp;
  direct_head.output_offset = out_zp;

  const auto* flt_scales = flt_t->quantization()->scale();
  if (flt_scales->size() > 1) {
    if (static_cast<uint32_t>(flt_scales->size()) != active_class_count) {
      return -5;
    }
    direct_head.per_channel = 1u;
    for (uint32_t c = 0; c < active_class_count; ++c) {
      const double real_mult =
          in_scale * static_cast<double>(flt_scales->Get(c)) / out_scale;
      int shift_tmp = 0; tflite::QuantizeMultiplier(real_mult, &head_pc_mult[c], &shift_tmp); head_pc_shift[c] = shift_tmp;
    }
  } else {
    direct_head.per_channel = 0u;
    const double real_mult =
        in_scale * static_cast<double>(flt_scales->Get(0)) / out_scale;
    int shift_tmp = 0; tflite::QuantizeMultiplier(real_mult, &direct_head.multiplier, &shift_tmp); direct_head.shift = shift_tmp;
  }

  direct_head.activation_min = -128;
  direct_head.activation_max = 127;
  const auto* fc_opts = fc->builtin_options_as_FullyConnectedOptions();
  if (fc_opts) {
    if (fc_opts->fused_activation_function() ==
        tflite::ActivationFunctionType_RELU) {
      direct_head.activation_min = out_zp;
    }
  }

  // Prepare Softmax exp LUT with the exact same fixed-point math as TFLM.
  float beta = 1.0f;
  const auto* sm_opts = sm->builtin_options_as_SoftmaxOptions();
  if (sm_opts) beta = sm_opts->beta();
  static constexpr int kScaledDiffIntegerBits = 5;
  const double input_beta_real_multiplier =
      std::min(static_cast<double>(beta) * out_scale *
                   static_cast<double>(1 << (31 - kScaledDiffIntegerBits)),
               static_cast<double>((1ll << 31) - 1.0));
  tflite::SoftmaxParams sm_params = {};
  int left_shift_tmp = 0; tflite::QuantizeMultiplierGreaterThanOne(input_beta_real_multiplier, &sm_params.input_multiplier, &left_shift_tmp); sm_params.input_left_shift = left_shift_tmp;
  sm_params.diff_min = -tflite::CalculateInputRadius(
      kScaledDiffIntegerBits, sm_params.input_left_shift);
  tflite::PopulateSoftmaxVceTable(sm_params, head_softmax_lut);

  if (dsa_softmax_prepare(&direct_head.softmax_plan, active_class_count,
                          head_softmax_lut) != DSA_SUCCESS) {
    return -6;
  }

  direct_head.valid = true;
  return 0;
}

const dsa_prepared_t* GetHeadFcPlan(uint32_t rows) {
  if (!direct_head.valid || rows == 0u || rows > kMaxBatchTile) return nullptr;
  for (uint32_t i = 0; i < kPlanCacheSlots; ++i) {
    if (direct_head.fc_cache[i].rows == rows &&
        direct_head.fc_cache[i].prepared.valid == DSA_PREPARED_VALID) {
      return &direct_head.fc_cache[i].prepared;
    }
  }
  const uint32_t slot = direct_head.next_slot % kPlanCacheSlots;
  direct_head.next_slot = (slot + 1u) % kPlanCacheSlots;

  dsa_prepared_matmul_s8_config_t config = {};
  config.filter_base = direct_head.filter_base;
  config.bias_base = direct_head.bias_base;
  config.rows = rows;
  config.depth = config.input_stride = config.filter_stride = active_feature_bytes;
  config.channels = config.output_stride = active_class_count;
  config.per_channel = direct_head.per_channel;
  config.dataflow_mode = DSA_SCHEDULE_WS;
  config.input_offset = direct_head.input_offset;
  config.filter_offset = direct_head.filter_offset;
  config.output_offset = direct_head.output_offset;
  config.multiplier = direct_head.multiplier;
  config.shift = direct_head.shift;
  config.multiplier_base = direct_head.per_channel
      ? static_cast<uint32_t>(reinterpret_cast<uintptr_t>(head_pc_mult))
      : 0u;
  config.shift_base = direct_head.per_channel
      ? static_cast<uint32_t>(reinterpret_cast<uintptr_t>(head_pc_shift))
      : 0u;
  config.activation_min = direct_head.activation_min;
  config.activation_max = direct_head.activation_max;
  config.lhs_tile_packed = 0u;
  config.rhs_tile_packed = 0u;

  if (dsa_prepare_matmul_s8(&direct_head.fc_cache[slot].prepared, &config) !=
      DSA_SUCCESS) {
    direct_head.fc_cache[slot].rows = 0u;
    return nullptr;
  }
  direct_head.fc_cache[slot].rows = rows;
  return &direct_head.fc_cache[slot].prepared;
}
}  // namespace

extern "C" int tflm_learning_reset_head(uint32_t head_address) {
  head_model = tflite::GetModel(reinterpret_cast<const void*>(head_address));
  if (!IsClassifierHeadModel(head_model, active_feature_bytes,
                             active_class_count)) {
    return -2;
  }
  return PrepareDirectHead();
}

extern "C" int tflm_learning_reset_ex(uint32_t backbone_address,
                                      uint32_t head_address,
                                      uint32_t input_bytes,
                                      uint32_t feature_bytes,
                                      uint32_t class_count) {
  if (EnsureResolver()) return resolver_status;
  tflite::InitializeTarget();

  active_input_bytes = input_bytes;
  active_feature_bytes = feature_bytes;
  active_class_count = class_count;

  if (backbone_interpreter) {
    backbone_interpreter->~MicroInterpreter();
    backbone_interpreter = nullptr;
  }
  backbone_model = nullptr;

  if (backbone_address != 0u) {
    backbone_model =
        tflite::GetModel(reinterpret_cast<const void*>(backbone_address));
    if (!backbone_model || backbone_model->version() != TFLITE_SCHEMA_VERSION ||
        !backbone_model->subgraphs() ||
        backbone_model->subgraphs()->size() != 1) {
      return -5;
    }
    uint8_t* backbone_arena = full_network_arena + kHeadArenaBytes;
    std::memset(backbone_arena, 0, kBackboneArenaBytes);
    backbone_interpreter =
        new (backbone_interpreter_storage) tflite::MicroInterpreter(
            backbone_model, resolver, backbone_arena, kBackboneArenaBytes);
    if (backbone_interpreter->AllocateTensors() != kTfLiteOk) {
      backbone_interpreter->~MicroInterpreter();
      backbone_interpreter = nullptr;
      return -6;
    }
    TfLiteTensor* b_in = backbone_interpreter->input(0);
    TfLiteTensor* b_out = backbone_interpreter->output(0);
    if (!b_in || !b_out || b_in->type != kTfLiteInt8 ||
        b_out->type != kTfLiteInt8 || b_in->bytes != active_input_bytes ||
        b_out->bytes != active_feature_bytes) {
      backbone_interpreter->~MicroInterpreter();
      backbone_interpreter = nullptr;
      return -7;
    }
  } else if (active_input_bytes != active_feature_bytes) {
    return -8;
  }

  return tflm_learning_reset_head(head_address);
}

extern "C" int tflm_learning_reset(uint32_t model_address) {
  return tflm_learning_reset_ex(0u, model_address, 64u, 64u, 10u);
}

extern "C" int tflm_learning_extract_features(const int8_t* raw_input,
                                              int8_t* features) {
  if (!raw_input || !features) return -1;
  if (!backbone_interpreter) {
    std::memcpy(features, raw_input, active_feature_bytes);
    return 0;
  }
  TfLiteTensor* b_in = backbone_interpreter->input(0);
  TfLiteTensor* b_out = backbone_interpreter->output(0);
  std::memcpy(b_in->data.int8, raw_input, active_input_bytes);
  if (backbone_interpreter->Invoke() != kTfLiteOk) return -2;
  std::memcpy(features, b_out->data.int8, active_feature_bytes);
  return 0;
}

extern "C" int tflm_learning_invoke_batch(const int8_t* features,
                                          uint32_t num_rows,
                                          int8_t* probabilities) {
  if (!features || !probabilities || !direct_head.valid || num_rows == 0u) {
    return -1;
  }
  uint32_t offset = 0u;
  while (offset < num_rows) {
    const uint32_t chunk = (num_rows - offset > kMaxBatchTile)
                               ? kMaxBatchTile
                               : (num_rows - offset);
    const dsa_prepared_t* plan = GetHeadFcPlan(chunk);
    if (!plan) return -2;
    if (dsa_prepared_execute(plan, features + offset * active_feature_bytes,
                             head_fc_logits) != DSA_SUCCESS) {
      return -3;
    }
    if (dsa_softmax_execute_batch(&direct_head.softmax_plan, chunk,
                                  head_fc_logits,
                                  probabilities + offset * active_class_count) !=
        DSA_SUCCESS) {
      return -4;
    }
    offset += chunk;
  }
  return 0;
}

extern "C" int tflm_learning_invoke_batch_logits(const int8_t* features,
                                                 uint32_t num_rows,
                                                 int8_t* logits) {
  if (!features || !logits || !direct_head.valid || num_rows == 0u) {
    return -1;
  }
  uint32_t offset = 0u;
  while (offset < num_rows) {
    const uint32_t chunk = (num_rows - offset > kMaxBatchTile)
                               ? kMaxBatchTile
                               : (num_rows - offset);
    const dsa_prepared_t* plan = GetHeadFcPlan(chunk);
    if (!plan) return -2;
    if (dsa_prepared_execute(plan, features + offset * active_feature_bytes,
                             logits + offset * active_class_count) !=
        DSA_SUCCESS) {
      return -3;
    }
    offset += chunk;
  }
  return 0;
}

extern "C" int tflm_learning_invoke(const int8_t* features,
                                     int8_t* probabilities) {
  return tflm_learning_invoke_batch(features, 1u, probabilities);
}

extern "C" int8_t* tflm_learning_weights(uint32_t* weight_bytes) {
  if (!weight_bytes || !head_model ||
      !IsClassifierHeadModel(head_model, active_feature_bytes,
                             active_class_count)) {
    return nullptr;
  }
  const auto* graph = head_model->subgraphs()->Get(0);
  const int filter_index = graph->operators()->Get(0)->inputs()->Get(1);
  const auto* filter = graph->tensors()->Get(filter_index);
  const auto* data = head_model->buffers()->Get(filter->buffer())->data();
  *weight_bytes = data->size();
  int8_t* weights =
      reinterpret_cast<int8_t*>(const_cast<uint8_t*>(data->Data()));
  if (reinterpret_cast<uintptr_t>(weights) & 63u) return nullptr;
  return weights;
}
