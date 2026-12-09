// SPDX-License-Identifier: Apache-2.0
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "tensorflow/lite/micro/micro_interpreter.h"
#include "tensorflow/lite/schema/schema_generated.h"

namespace {
constexpr int kDefaultInputCount = 64;
constexpr int kDefaultClassCount = 10;

std::vector<uint8_t> ReadBytes(const std::string& path) {
  std::ifstream input(path, std::ios::binary);
  if (!input) throw std::runtime_error("cannot open " + path);
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(input), {});
}

std::vector<float> ReadFloatList(const std::string& path) {
  std::ifstream input(path);
  if (!input) throw std::runtime_error("cannot open " + path);
  std::vector<float> values;
  float value = 0.0f;
  while (input >> value) values.push_back(value);
  if (values.empty()) throw std::runtime_error("empty float list: " + path);
  return values;
}

std::unique_ptr<tflite::TensorT> MakeTensor(
    std::string name, std::vector<int32_t> shape, tflite::TensorType type,
    uint32_t buffer, std::vector<float> scales, std::vector<int64_t> zps,
    int32_t quantized_dimension = 0) {
  auto tensor = std::make_unique<tflite::TensorT>();
  tensor->name = std::move(name);
  tensor->shape = std::move(shape);
  tensor->type = type;
  tensor->buffer = buffer;
  if (!scales.empty()) {
    tensor->quantization = std::make_unique<tflite::QuantizationParametersT>();
    tensor->quantization->scale = std::move(scales);
    tensor->quantization->zero_point = std::move(zps);
    tensor->quantization->quantized_dimension = quantized_dimension;
  }
  return tensor;
}

std::unique_ptr<tflite::TensorT> MakeScalarQuantTensor(
    std::string name, std::vector<int32_t> shape, tflite::TensorType type,
    uint32_t buffer, float scale, int64_t zp = 0) {
  return MakeTensor(std::move(name), std::move(shape), type, buffer, {scale},
                    {zp}, 0);
}

std::unique_ptr<tflite::OperatorCodeT> MakeOpCode(tflite::BuiltinOperator op,
                                                  int32_t version) {
  auto code = std::make_unique<tflite::OperatorCodeT>();
  code->deprecated_builtin_code = static_cast<int8_t>(op);
  code->builtin_code = op;
  code->version = version;
  return code;
}

void AddBuffer(tflite::ModelT& model, const std::vector<uint8_t>& bytes) {
  auto buffer = std::make_unique<tflite::BufferT>();
  buffer->data = bytes;
  model.buffers.push_back(std::move(buffer));
}

void AddEmptyBuffer(tflite::ModelT& model) {
  model.buffers.push_back(std::make_unique<tflite::BufferT>());
}

std::vector<uint8_t> PackInt32s(const std::vector<int32_t>& values) {
  std::vector<uint8_t> bytes(values.size() * sizeof(int32_t));
  std::memcpy(bytes.data(), values.data(), bytes.size());
  return bytes;
}

void SaveAndReport(const tflite::ModelT& model, const std::string& out_path,
                   int weight_tensor_index) {
  flatbuffers::DefaultAllocator allocator;
  flatbuffers::FlatBufferBuilder builder(4096, &allocator, false);
  const auto root = tflite::Model::Pack(builder, &model);
  tflite::FinishModelBuffer(builder, root);
  flatbuffers::Verifier verifier(builder.GetBufferPointer(), builder.GetSize());
  if (!tflite::VerifyModelBuffer(verifier)) {
    throw std::runtime_error("generated TFLite model failed verification");
  }
  std::ofstream output(out_path, std::ios::binary);
  output.write(reinterpret_cast<const char*>(builder.GetBufferPointer()),
               static_cast<std::streamsize>(builder.GetSize()));
  if (!output) throw std::runtime_error("cannot write model");
  std::cout << "TFLITE_MODEL_BYTES=" << builder.GetSize() << '\n';
  if (weight_tensor_index >= 0) {
    const auto* generated_model = tflite::GetModel(builder.GetBufferPointer());
    const auto* generated_filter =
        generated_model->subgraphs()->Get(0)->tensors()->Get(weight_tensor_index);
    const auto* generated_weights =
        generated_model->buffers()->Get(generated_filter->buffer())->data();
    std::cout << "TFLITE_WEIGHT_OFFSET="
              << (generated_weights->Data() - builder.GetBufferPointer()) << '\n';
  }
}

int BuildHead(const std::string& out_path, const std::string& weight_path,
              const std::string& bias_path, float weight_scale, int in_dim,
              int out_dim, float input_scale, int64_t input_zp,
              float logit_scale) {
  const auto weights = ReadBytes(weight_path);
  const auto biases = ReadBytes(bias_path);
  if (weights.size() != static_cast<size_t>(in_dim * out_dim) ||
      biases.size() != static_cast<size_t>(out_dim) * sizeof(int32_t) ||
      !(weight_scale > 0.0f) || !(input_scale > 0.0f) || !(logit_scale > 0.0f)) {
    throw std::runtime_error("unexpected head quantized parameter size or scale");
  }

  tflite::ModelT model;
  model.version = TFLITE_SCHEMA_VERSION;
  model.description = "INT8 FC+Softmax head for on-device LCV-QZO-Int fine-tuning";
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_FULLY_CONNECTED, 4));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_SOFTMAX, 2));

  AddEmptyBuffer(model);
  AddBuffer(model, weights);
  AddBuffer(model, biases);

  auto graph = std::make_unique<tflite::SubGraphT>();
  graph->name = "trainable_classifier_head";
  graph->inputs = {0};
  graph->outputs = {4};
  graph->tensors.push_back(MakeScalarQuantTensor(
      "features", {1, in_dim}, tflite::TensorType_INT8, 0, input_scale,
      input_zp));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "classifier_weights", {out_dim, in_dim}, tflite::TensorType_INT8, 1,
      weight_scale, 0));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "classifier_bias", {out_dim}, tflite::TensorType_INT32, 2,
      input_scale * weight_scale, 0));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "logits", {1, out_dim}, tflite::TensorType_INT8, 0, logit_scale, 0));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "probabilities", {1, out_dim}, tflite::TensorType_INT8, 0,
      1.0f / 256.0f, -128));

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
  SaveAndReport(model, out_path, 1);
  return 0;
}

int BuildCnnBackbone(const std::string& out_path,
                     const std::string& conv1_w_path,
                     const std::string& conv1_b_path,
                     const std::string& conv1_scales_path,
                     float input_scale, float conv1_out_scale,
                     int64_t conv1_out_zp) {
  const auto conv1_w = ReadBytes(conv1_w_path);
  const auto conv1_b = ReadBytes(conv1_b_path);
  const auto conv1_scales = ReadFloatList(conv1_scales_path);
  constexpr int kOutCh = 4;
  if (conv1_w.size() != static_cast<size_t>(kOutCh * 3 * 3 * 1) ||
      conv1_b.size() != static_cast<size_t>(kOutCh) * sizeof(int32_t) ||
      conv1_scales.size() != static_cast<size_t>(kOutCh)) {
    throw std::runtime_error("unexpected cnn_backbone parameter dimensions");
  }
  std::vector<int64_t> zero_zps(kOutCh, 0);
  std::vector<float> bias_scales(kOutCh);
  for (int i = 0; i < kOutCh; ++i) bias_scales[i] = input_scale * conv1_scales[i];

  tflite::ModelT model;
  model.version = TFLITE_SCHEMA_VERSION;
  model.description = "INT8 2D CNN backbone (Conv2D+AvgPool2D+Reshape)";
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_CONV_2D, 3));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_AVERAGE_POOL_2D, 2));
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_RESHAPE, 1));

  AddEmptyBuffer(model);                      // 0
  AddBuffer(model, conv1_w);                  // 1
  AddBuffer(model, conv1_b);                  // 2
  AddBuffer(model, PackInt32s({1, 64}));      // 3

  auto graph = std::make_unique<tflite::SubGraphT>();
  graph->name = "cnn_feature_backbone";
  graph->inputs = {0};
  graph->outputs = {6};
  // 0: input [1, 16, 16, 1]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "image_16x16", {1, 16, 16, 1}, tflite::TensorType_INT8, 0, input_scale, 0));
  // 1: conv1 filter [4, 3, 3, 1] per-channel (quantized_dimension = 0)
  graph->tensors.push_back(MakeTensor(
      "conv1_weight", {kOutCh, 3, 3, 1}, tflite::TensorType_INT8, 1,
      conv1_scales, zero_zps, 0));
  // 2: conv1 bias [4]
  graph->tensors.push_back(MakeTensor(
      "conv1_bias", {kOutCh}, tflite::TensorType_INT32, 2,
      bias_scales, zero_zps, 0));
  // 3: conv1 out [1, 8, 8, 4]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "conv1_out", {1, 8, 8, kOutCh}, tflite::TensorType_INT8, 0,
      conv1_out_scale, conv1_out_zp));
  // 4: pool out [1, 4, 4, 4]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "pool_out", {1, 4, 4, kOutCh}, tflite::TensorType_INT8, 0,
      conv1_out_scale, conv1_out_zp));
  // 5: reshape shape [2]
  graph->tensors.push_back(MakeTensor(
      "reshape_shape", {2}, tflite::TensorType_INT32, 3, {}, {}, 0));
  // 6: features [1, 64]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "features", {1, 64}, tflite::TensorType_INT8, 0,
      conv1_out_scale, conv1_out_zp));

  auto conv1 = std::make_unique<tflite::OperatorT>();
  conv1->opcode_index = 0;
  conv1->inputs = {0, 1, 2};
  conv1->outputs = {3};
  tflite::Conv2DOptionsT conv1_opt;
  conv1_opt.padding = tflite::Padding_SAME;
  conv1_opt.stride_w = 2;
  conv1_opt.stride_h = 2;
  conv1_opt.fused_activation_function = tflite::ActivationFunctionType_RELU;
  conv1->builtin_options.Set(std::move(conv1_opt));
  graph->operators.push_back(std::move(conv1));

  auto pool = std::make_unique<tflite::OperatorT>();
  pool->opcode_index = 1;
  pool->inputs = {3};
  pool->outputs = {4};
  tflite::Pool2DOptionsT pool_opt;
  pool_opt.padding = tflite::Padding_VALID;
  pool_opt.stride_w = 2;
  pool_opt.stride_h = 2;
  pool_opt.filter_width = 2;
  pool_opt.filter_height = 2;
  pool_opt.fused_activation_function = tflite::ActivationFunctionType_NONE;
  pool->builtin_options.Set(std::move(pool_opt));
  graph->operators.push_back(std::move(pool));

  auto reshape = std::make_unique<tflite::OperatorT>();
  reshape->opcode_index = 2;
  reshape->inputs = {4, 5};
  reshape->outputs = {6};
  tflite::ReshapeOptionsT reshape_opt;
  reshape_opt.new_shape = {1, 64};
  reshape->builtin_options.Set(std::move(reshape_opt));
  graph->operators.push_back(std::move(reshape));

  model.subgraphs.push_back(std::move(graph));
  SaveAndReport(model, out_path, -1);
  return 0;
}

int BuildDscnnBackbone(const std::string& out_path,
                       const std::string& conv1_w_path,
                       const std::string& conv1_b_path,
                       const std::string& conv1_scales_path,
                       const std::string& dw_w_path,
                       const std::string& dw_b_path,
                       const std::string& dw_scales_path,
                       float input_scale, float conv1_out_scale,
                       int64_t conv1_out_zp, float dw_out_scale,
                       int64_t dw_out_zp) {
  const auto conv1_w = ReadBytes(conv1_w_path);
  const auto conv1_b = ReadBytes(conv1_b_path);
  const auto conv1_scales = ReadFloatList(conv1_scales_path);
  const auto dw_w = ReadBytes(dw_w_path);
  const auto dw_b = ReadBytes(dw_b_path);
  const auto dw_scales = ReadFloatList(dw_scales_path);
  constexpr int kOutCh = 4;
  if (conv1_w.size() != static_cast<size_t>(kOutCh * 3 * 3 * 1) ||
      conv1_b.size() != static_cast<size_t>(kOutCh) * sizeof(int32_t) ||
      conv1_scales.size() != static_cast<size_t>(kOutCh) ||
      dw_w.size() != static_cast<size_t>(1 * 3 * 3 * kOutCh) ||
      dw_b.size() != static_cast<size_t>(kOutCh) * sizeof(int32_t) ||
      dw_scales.size() != static_cast<size_t>(kOutCh)) {
    throw std::runtime_error("unexpected dscnn_backbone parameter dimensions");
  }
  std::vector<int64_t> zero_zps(kOutCh, 0);
  std::vector<float> conv1_b_scales(kOutCh);
  std::vector<float> dw_b_scales(kOutCh);
  for (int i = 0; i < kOutCh; ++i) {
    conv1_b_scales[i] = input_scale * conv1_scales[i];
    dw_b_scales[i] = conv1_out_scale * dw_scales[i];
  }

  tflite::ModelT model;
  model.version = TFLITE_SCHEMA_VERSION;
  model.description = "INT8 DS-CNN backbone (Conv2D+DepthwiseConv2D+AvgPool2D+Reshape)";
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_CONV_2D, 3));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_DEPTHWISE_CONV_2D, 3));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_AVERAGE_POOL_2D, 2));
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_RESHAPE, 1));

  AddEmptyBuffer(model);                      // 0
  AddBuffer(model, conv1_w);                  // 1
  AddBuffer(model, conv1_b);                  // 2
  AddBuffer(model, dw_w);                     // 3
  AddBuffer(model, dw_b);                     // 4
  AddBuffer(model, PackInt32s({1, 64}));      // 5

  auto graph = std::make_unique<tflite::SubGraphT>();
  graph->name = "dscnn_feature_backbone";
  graph->inputs = {0};
  graph->outputs = {9};
  // 0: input [1, 16, 16, 1]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "image_16x16", {1, 16, 16, 1}, tflite::TensorType_INT8, 0, input_scale, 0));
  // 1: conv1 filter [4, 3, 3, 1]
  graph->tensors.push_back(MakeTensor(
      "conv1_weight", {kOutCh, 3, 3, 1}, tflite::TensorType_INT8, 1,
      conv1_scales, zero_zps, 0));
  // 2: conv1 bias [4]
  graph->tensors.push_back(MakeTensor(
      "conv1_bias", {kOutCh}, tflite::TensorType_INT32, 2,
      conv1_b_scales, zero_zps, 0));
  // 3: conv1 out [1, 8, 8, 4]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "conv1_out", {1, 8, 8, kOutCh}, tflite::TensorType_INT8, 0,
      conv1_out_scale, conv1_out_zp));
  // 4: dw filter [1, 3, 3, 4] (quantized_dimension = 3 for DepthwiseConv2D)
  graph->tensors.push_back(MakeTensor(
      "dw_weight", {1, 3, 3, kOutCh}, tflite::TensorType_INT8, 3,
      dw_scales, zero_zps, 3));
  // 5: dw bias [4]
  graph->tensors.push_back(MakeTensor(
      "dw_bias", {kOutCh}, tflite::TensorType_INT32, 4,
      dw_b_scales, zero_zps, 0));
  // 6: dw out [1, 8, 8, 4]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "dw_out", {1, 8, 8, kOutCh}, tflite::TensorType_INT8, 0,
      dw_out_scale, dw_out_zp));
  // 7: pool out [1, 4, 4, 4]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "pool_out", {1, 4, 4, kOutCh}, tflite::TensorType_INT8, 0,
      dw_out_scale, dw_out_zp));
  // 8: reshape shape [2]
  graph->tensors.push_back(MakeTensor(
      "reshape_shape", {2}, tflite::TensorType_INT32, 5, {}, {}, 0));
  // 9: features [1, 64]
  graph->tensors.push_back(MakeScalarQuantTensor(
      "features", {1, 64}, tflite::TensorType_INT8, 0,
      dw_out_scale, dw_out_zp));

  auto conv1 = std::make_unique<tflite::OperatorT>();
  conv1->opcode_index = 0;
  conv1->inputs = {0, 1, 2};
  conv1->outputs = {3};
  tflite::Conv2DOptionsT conv1_opt;
  conv1_opt.padding = tflite::Padding_SAME;
  conv1_opt.stride_w = 2;
  conv1_opt.stride_h = 2;
  conv1_opt.fused_activation_function = tflite::ActivationFunctionType_RELU;
  conv1->builtin_options.Set(std::move(conv1_opt));
  graph->operators.push_back(std::move(conv1));

  auto dw = std::make_unique<tflite::OperatorT>();
  dw->opcode_index = 1;
  dw->inputs = {3, 4, 5};
  dw->outputs = {6};
  tflite::DepthwiseConv2DOptionsT dw_opt;
  dw_opt.padding = tflite::Padding_SAME;
  dw_opt.stride_w = 1;
  dw_opt.stride_h = 1;
  dw_opt.depth_multiplier = 1;
  dw_opt.fused_activation_function = tflite::ActivationFunctionType_RELU;
  dw->builtin_options.Set(std::move(dw_opt));
  graph->operators.push_back(std::move(dw));

  auto pool = std::make_unique<tflite::OperatorT>();
  pool->opcode_index = 2;
  pool->inputs = {6};
  pool->outputs = {7};
  tflite::Pool2DOptionsT pool_opt;
  pool_opt.padding = tflite::Padding_VALID;
  pool_opt.stride_w = 2;
  pool_opt.stride_h = 2;
  pool_opt.filter_width = 2;
  pool_opt.filter_height = 2;
  pool_opt.fused_activation_function = tflite::ActivationFunctionType_NONE;
  pool->builtin_options.Set(std::move(pool_opt));
  graph->operators.push_back(std::move(pool));

  auto reshape = std::make_unique<tflite::OperatorT>();
  reshape->opcode_index = 3;
  reshape->inputs = {7, 8};
  reshape->outputs = {9};
  tflite::ReshapeOptionsT reshape_opt;
  reshape_opt.new_shape = {1, 64};
  reshape->builtin_options.Set(std::move(reshape_opt));
  graph->operators.push_back(std::move(reshape));

  model.subgraphs.push_back(std::move(graph));
  SaveAndReport(model, out_path, -1);
  return 0;
}

int BuildMlpBackbone(const std::string& out_path,
                     const std::string& fc1_w_path,
                     const std::string& fc1_b_path,
                     float input_scale, float fc1_w_scale,
                     float fc1_out_scale, int64_t fc1_out_zp,
                     int in_dim, int out_dim) {
  const auto fc1_w = ReadBytes(fc1_w_path);
  const auto fc1_b = ReadBytes(fc1_b_path);
  if (fc1_w.size() != static_cast<size_t>(in_dim * out_dim) ||
      fc1_b.size() != static_cast<size_t>(out_dim) * sizeof(int32_t)) {
    throw std::runtime_error("unexpected mlp_backbone parameter dimensions");
  }

  tflite::ModelT model;
  model.version = TFLITE_SCHEMA_VERSION;
  model.description = "INT8 MLP hidden-layer backbone (FC+ReLU)";
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_FULLY_CONNECTED, 4));

  AddEmptyBuffer(model);
  AddBuffer(model, fc1_w);
  AddBuffer(model, fc1_b);

  auto graph = std::make_unique<tflite::SubGraphT>();
  graph->name = "mlp_feature_backbone";
  graph->inputs = {0};
  graph->outputs = {3};
  graph->tensors.push_back(MakeScalarQuantTensor(
      "sensor_input", {1, in_dim}, tflite::TensorType_INT8, 0, input_scale, 0));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "fc1_weight", {out_dim, in_dim}, tflite::TensorType_INT8, 1,
      fc1_w_scale, 0));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "fc1_bias", {out_dim}, tflite::TensorType_INT32, 2,
      input_scale * fc1_w_scale, 0));
  graph->tensors.push_back(MakeScalarQuantTensor(
      "hidden_features", {1, out_dim}, tflite::TensorType_INT8, 0,
      fc1_out_scale, fc1_out_zp));

  auto fc1 = std::make_unique<tflite::OperatorT>();
  fc1->opcode_index = 0;
  fc1->inputs = {0, 1, 2};
  fc1->outputs = {3};
  tflite::FullyConnectedOptionsT fc1_opt;
  fc1_opt.fused_activation_function = tflite::ActivationFunctionType_RELU;
  fc1_opt.quantized_bias_type = tflite::TensorType_INT32;
  fc1->builtin_options.Set(std::move(fc1_opt));
  graph->operators.push_back(std::move(fc1));

  model.subgraphs.push_back(std::move(graph));
  SaveAndReport(model, out_path, -1);
  return 0;
}
}  // namespace

int main(int argc, char** argv) {
  try {
    if (argc == 5 && std::string(argv[1]) != "head") {
      return BuildHead(argv[1], argv[2], argv[3], std::stof(argv[4]),
                       kDefaultInputCount, kDefaultClassCount, 1.0f / 127.0f, 0,
                       1.0f / 16.0f);
    }
    if (argc < 2) {
      std::cerr << "usage: model_builder <head|cnn_backbone|dscnn_backbone|mlp_backbone> ...\n";
      return 2;
    }
    const std::string mode = argv[1];
    if (mode == "head" && (argc == 10 || argc == 11)) {
      const float logit_scale = argc == 11 ? std::stof(argv[10]) : (1.0f / 16.0f);
      return BuildHead(argv[2], argv[3], argv[4], std::stof(argv[5]),
                       std::stoi(argv[6]), std::stoi(argv[7]),
                       std::stof(argv[8]), std::stoll(argv[9]), logit_scale);
    }
    if (mode == "cnn_backbone" && argc == 9) {
      return BuildCnnBackbone(argv[2], argv[3], argv[4], argv[5],
                              std::stof(argv[6]), std::stof(argv[7]),
                              std::stoll(argv[8]));
    }
    if (mode == "dscnn_backbone" && argc == 14) {
      return BuildDscnnBackbone(argv[2], argv[3], argv[4], argv[5],
                                argv[6], argv[7], argv[8],
                                std::stof(argv[9]), std::stof(argv[10]),
                                std::stoll(argv[11]), std::stof(argv[12]),
                                std::stoll(argv[13]));
    }
    if (mode == "mlp_backbone" && argc == 11) {
      return BuildMlpBackbone(argv[2], argv[3], argv[4],
                              std::stof(argv[5]), std::stof(argv[6]),
                              std::stof(argv[7]), std::stoll(argv[8]),
                              std::stoi(argv[9]), std::stoi(argv[10]));
    }
    std::cerr << "invalid arguments for mode: " << mode << " (argc=" << argc << ")\n";
    return 2;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
