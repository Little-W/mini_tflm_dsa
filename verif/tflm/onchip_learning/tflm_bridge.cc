// SPDX-License-Identifier: Apache-2.0
#include "tflm_bridge.h"

#include <cstring>
#include <new>

#include "tensorflow/lite/c/common.h"
#include "tensorflow/lite/micro/micro_interpreter.h"
#include "tensorflow/lite/micro/micro_mutable_op_resolver.h"
#include "tensorflow/lite/micro/system_setup.h"
#include "tensorflow/lite/schema/schema_generated.h"

extern "C" {
alignas(16) uint8_t full_network_arena[96u * 1024u];
}

namespace {
constexpr size_t kHeadArenaBytes = 48u * 1024u;
constexpr size_t kBackboneArenaBytes = 48u * 1024u;

alignas(tflite::MicroInterpreter) uint8_t head_interpreter_storage[
    sizeof(tflite::MicroInterpreter)];
alignas(tflite::MicroInterpreter) uint8_t backbone_interpreter_storage[
    sizeof(tflite::MicroInterpreter)];

tflite::MicroMutableOpResolver<6> resolver;
tflite::MicroInterpreter* head_interpreter;
tflite::MicroInterpreter* backbone_interpreter;
const tflite::Model* head_model;
const tflite::Model* backbone_model;
bool resolver_ready;
int resolver_status;

uint32_t active_input_bytes = 64u;
uint32_t active_feature_bytes = 64u;
uint32_t active_class_count = 10u;

int EnsureResolver() {
  if (!resolver_ready) {
    resolver_status = (resolver.AddFullyConnected() == kTfLiteOk &&
                       resolver.AddSoftmax() == kTfLiteOk &&
                       resolver.AddConv2D() == kTfLiteOk &&
                       resolver.AddDepthwiseConv2D() == kTfLiteOk &&
                       resolver.AddAveragePool2D() == kTfLiteOk &&
                       resolver.AddReshape() == kTfLiteOk)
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
  if (!fc || !fc->inputs() || fc->inputs()->size() != 3) return false;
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
}  // namespace

extern "C" int tflm_learning_reset_head(uint32_t head_address) {
  if (EnsureResolver()) return resolver_status;
  head_model = tflite::GetModel(reinterpret_cast<const void*>(head_address));
  if (!IsClassifierHeadModel(head_model, active_feature_bytes,
                             active_class_count)) {
    return -2;
  }
  if (head_interpreter) {
    head_interpreter->~MicroInterpreter();
    head_interpreter = nullptr;
  }
  uint8_t* head_arena = full_network_arena;
  std::memset(head_arena, 0, kHeadArenaBytes);
  head_interpreter = new (head_interpreter_storage) tflite::MicroInterpreter(
      head_model, resolver, head_arena, kHeadArenaBytes);
  if (head_interpreter->AllocateTensors() != kTfLiteOk) {
    head_interpreter->~MicroInterpreter();
    head_interpreter = nullptr;
    return -3;
  }
  TfLiteTensor* input = head_interpreter->input(0);
  TfLiteTensor* output = head_interpreter->output(0);
  if (!input || !output || input->type != kTfLiteInt8 ||
      output->type != kTfLiteInt8 || input->bytes != active_feature_bytes ||
      output->bytes != active_class_count) {
    head_interpreter->~MicroInterpreter();
    head_interpreter = nullptr;
    return -4;
  }
  return 0;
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

extern "C" int tflm_learning_invoke(const int8_t* features,
                                     int8_t* probabilities) {
  if (!features || !probabilities || !head_interpreter) return -1;
  TfLiteTensor* input = head_interpreter->input(0);
  TfLiteTensor* output = head_interpreter->output(0);
  std::memcpy(input->data.int8, features, active_feature_bytes);
  if (head_interpreter->Invoke() != kTfLiteOk) return -2;
  std::memcpy(probabilities, output->data.int8, active_class_count);
  return 0;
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
