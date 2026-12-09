// SPDX-License-Identifier: Apache-2.0
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

#include "tensorflow/lite/schema/schema_generated.h"
#include "tensorflow/lite/micro/micro_interpreter.h"

namespace {
constexpr int kInputCount = 64;
constexpr int kClassCount = 10;

std::vector<uint8_t> ReadBytes(const std::string& path) {
  std::ifstream input(path, std::ios::binary);
  if (!input) throw std::runtime_error("cannot open " + path);
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(input), {});
}

std::unique_ptr<tflite::TensorT> MakeTensor(
    std::string name, std::vector<int32_t> shape, tflite::TensorType type,
    uint32_t buffer, float scale) {
  auto tensor = std::make_unique<tflite::TensorT>();
  tensor->name = std::move(name);
  tensor->shape = std::move(shape);
  tensor->type = type;
  tensor->buffer = buffer;
  tensor->quantization = std::make_unique<tflite::QuantizationParametersT>();
  tensor->quantization->scale = {scale};
  tensor->quantization->zero_point = {0};
  tensor->quantization->quantized_dimension = 0;
  return tensor;
}

void SetBuffer(tflite::BufferT* buffer, const std::vector<uint8_t>& bytes) {
  buffer->data = bytes;
}
}  // namespace

int main(int argc, char** argv) {
  if (argc != 5) {
    std::cerr << "usage: model_builder MODEL WEIGHTS BIASES WEIGHT_SCALE\n";
    return 2;
  }
  try {
    const float weight_scale = std::stof(argv[4]);
    const float input_scale = 1.0f / 127.0f;
    const float logit_scale = 1.0f / 16.0f;
    const auto weights = ReadBytes(argv[2]);
    const auto biases = ReadBytes(argv[3]);
    if (weights.size() != kInputCount * kClassCount ||
        biases.size() != kClassCount * sizeof(int32_t) ||
        !(weight_scale > 0.0f)) {
      throw std::runtime_error("unexpected quantized parameter size or scale");
    }

    tflite::ModelT model;
    model.version = TFLITE_SCHEMA_VERSION;
    model.description = "MNIST 8x8 INT8 digit classifier for on-device fine-tuning";

    auto fc_code = std::make_unique<tflite::OperatorCodeT>();
    fc_code->deprecated_builtin_code =
        static_cast<int8_t>(tflite::BuiltinOperator_FULLY_CONNECTED);
    fc_code->builtin_code = tflite::BuiltinOperator_FULLY_CONNECTED;
    fc_code->version = 4;
    model.operator_codes.push_back(std::move(fc_code));

    auto softmax_code = std::make_unique<tflite::OperatorCodeT>();
    softmax_code->deprecated_builtin_code =
        static_cast<int8_t>(tflite::BuiltinOperator_SOFTMAX);
    softmax_code->builtin_code = tflite::BuiltinOperator_SOFTMAX;
    softmax_code->version = 2;
    model.operator_codes.push_back(std::move(softmax_code));

    model.buffers.push_back(std::make_unique<tflite::BufferT>());
    auto weight_buffer = std::make_unique<tflite::BufferT>();
    SetBuffer(weight_buffer.get(), weights);
    model.buffers.push_back(std::move(weight_buffer));
    auto bias_buffer = std::make_unique<tflite::BufferT>();
    SetBuffer(bias_buffer.get(), biases);
    model.buffers.push_back(std::move(bias_buffer));

    auto graph = std::make_unique<tflite::SubGraphT>();
    graph->name = "mnist_digit_classifier";
    graph->inputs = {0};
    graph->outputs = {4};
    graph->tensors.push_back(MakeTensor(
        "gray_8x8", {1, kInputCount}, tflite::TensorType_INT8, 0, input_scale));
    graph->tensors.push_back(MakeTensor(
        "classifier_weights", {kClassCount, kInputCount},
        tflite::TensorType_INT8, 1, weight_scale));
    graph->tensors.push_back(MakeTensor(
        "classifier_bias", {kClassCount}, tflite::TensorType_INT32, 2,
        input_scale * weight_scale));
    graph->tensors.push_back(MakeTensor(
        "logits", {1, kClassCount}, tflite::TensorType_INT8, 0,
        logit_scale));
    graph->tensors.push_back(MakeTensor(
        "probabilities", {1, kClassCount}, tflite::TensorType_INT8, 0,
        1.0f / 256.0f));
    graph->tensors[4]->quantization->zero_point = {-128};

    auto fc = std::make_unique<tflite::OperatorT>();
    fc->opcode_index = 0;
    fc->inputs = {0, 1, 2};
    fc->outputs = {3};
    tflite::FullyConnectedOptionsT fc_options;
    fc_options.fused_activation_function = tflite::ActivationFunctionType_NONE;
    fc_options.quantized_bias_type = tflite::TensorType_INT32;
    fc->builtin_options.Set(std::move(fc_options));
    graph->operators.push_back(std::move(fc));

    auto softmax = std::make_unique<tflite::OperatorT>();
    softmax->opcode_index = 1;
    softmax->inputs = {3};
    softmax->outputs = {4};
    tflite::SoftmaxOptionsT softmax_options;
    softmax_options.beta = 1.0f;
    softmax->builtin_options.Set(std::move(softmax_options));
    graph->operators.push_back(std::move(softmax));
    model.subgraphs.push_back(std::move(graph));

    flatbuffers::DefaultAllocator allocator;
    flatbuffers::FlatBufferBuilder builder(2048, &allocator, false);
    const auto root = tflite::Model::Pack(builder, &model);
    tflite::FinishModelBuffer(builder, root);
    flatbuffers::Verifier verifier(builder.GetBufferPointer(), builder.GetSize());
    if (!tflite::VerifyModelBuffer(verifier)) {
      throw std::runtime_error("generated TFLite model failed verification");
    }
    std::ofstream output(argv[1], std::ios::binary);
    output.write(reinterpret_cast<const char*>(builder.GetBufferPointer()),
                  static_cast<std::streamsize>(builder.GetSize()));
    if (!output) throw std::runtime_error("cannot write model");
    std::cout << "TFLITE_MODEL_BYTES=" << builder.GetSize() << '\n';
    const auto* generated_model = tflite::GetModel(builder.GetBufferPointer());
    const auto* generated_filter =
        generated_model->subgraphs()->Get(0)->tensors()->Get(1);
    const auto* generated_weights =
        generated_model->buffers()->Get(generated_filter->buffer())->data();
    std::cout << "TFLITE_WEIGHT_OFFSET="
              << (generated_weights->Data() - builder.GetBufferPointer()) << '\n';
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
