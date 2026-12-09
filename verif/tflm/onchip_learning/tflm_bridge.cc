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
constexpr size_t kArenaBytes = 96u * 1024u;
constexpr int kInputCount = 64;
constexpr int kClassCount = 10;
constexpr uint32_t kWeightBytes = kInputCount * kClassCount;

alignas(tflite::MicroInterpreter) uint8_t interpreter_storage[
    sizeof(tflite::MicroInterpreter)];
tflite::MicroMutableOpResolver<2> resolver;
tflite::MicroInterpreter* interpreter;
const tflite::Model* model;
bool resolver_ready;
int resolver_status;

bool IsClassifierModel(const tflite::Model* candidate) {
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
      filter->shape()->Get(0) != kClassCount ||
      filter->shape()->Get(1) != kInputCount ||
      filter->buffer() >= candidate->buffers()->size()) {
    return false;
  }
  const auto* buffer = candidate->buffers()->Get(filter->buffer());
  return buffer && buffer->data() && buffer->data()->size() == kWeightBytes;
}
}  // namespace

extern "C" int tflm_learning_reset(uint32_t model_address) {
  if (!resolver_ready) {
    resolver_status = (resolver.AddFullyConnected() == kTfLiteOk &&
                       resolver.AddSoftmax() == kTfLiteOk)
                          ? 0
                          : -1;
    resolver_ready = true;
  }
  if (resolver_status) return resolver_status;

  tflite::InitializeTarget();
  model = tflite::GetModel(reinterpret_cast<const void*>(model_address));
  if (!IsClassifierModel(model)) return -2;
  if (interpreter) interpreter->~MicroInterpreter();
  std::memset(full_network_arena, 0, sizeof(full_network_arena));
  interpreter = new (interpreter_storage) tflite::MicroInterpreter(
      model, resolver, full_network_arena, sizeof(full_network_arena));
  if (interpreter->AllocateTensors() != kTfLiteOk) {
    interpreter = nullptr;
    return -3;
  }
  TfLiteTensor* input = interpreter->input(0);
  TfLiteTensor* output = interpreter->output(0);
  if (!input || !output || input->type != kTfLiteInt8 ||
      output->type != kTfLiteInt8 || input->bytes != kInputCount ||
      output->bytes != kClassCount) {
    interpreter->~MicroInterpreter();
    interpreter = nullptr;
    return -4;
  }
  return 0;
}

extern "C" int tflm_learning_invoke(const int8_t* features,
                                     int8_t* probabilities) {
  if (!features || !probabilities || !interpreter) return -1;
  TfLiteTensor* input = interpreter->input(0);
  TfLiteTensor* output = interpreter->output(0);
  std::memcpy(input->data.int8, features, kInputCount);
  if (interpreter->Invoke() != kTfLiteOk) return -2;
  std::memcpy(probabilities, output->data.int8, kClassCount);
  return 0;
}

extern "C" int8_t* tflm_learning_weights(uint32_t* weight_bytes) {
  if (!weight_bytes || !model || !IsClassifierModel(model)) return nullptr;
  const auto* graph = model->subgraphs()->Get(0);
  const int filter_index = graph->operators()->Get(0)->inputs()->Get(1);
  const auto* filter = graph->tensors()->Get(filter_index);
  const auto* data = model->buffers()->Get(filter->buffer())->data();
  *weight_bytes = data->size();
  int8_t* weights = reinterpret_cast<int8_t*>(const_cast<uint8_t*>(data->Data()));
  if (reinterpret_cast<uintptr_t>(weights) & 63u) return nullptr;
  return weights;
}
