// SPDX-License-Identifier: Apache-2.0
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <utility>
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

struct QuantSpec {
  float scale;
  int64_t zp;
};

std::map<std::string, QuantSpec> ReadQuantMap(const std::string& path) {
  std::ifstream input(path);
  if (!input) throw std::runtime_error("cannot open " + path);
  std::map<std::string, QuantSpec> table;
  std::string name;
  float scale = 0.0f;
  int64_t zp = 0;
  while (input >> name >> scale >> zp) {
    table[name] = QuantSpec{scale, zp};
  }
  return table;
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

uint32_t AddBuffer(tflite::ModelT& model, const std::vector<uint8_t>& bytes) {
  auto buffer = std::make_unique<tflite::BufferT>();
  buffer->data = bytes;
  const uint32_t idx = static_cast<uint32_t>(model.buffers.size());
  model.buffers.push_back(std::move(buffer));
  return idx;
}

uint32_t AddEmptyBuffer(tflite::ModelT& model) {
  const uint32_t idx = static_cast<uint32_t>(model.buffers.size());
  model.buffers.push_back(std::make_unique<tflite::BufferT>());
  return idx;
}

std::vector<uint8_t> PackInt32s(const std::vector<int32_t>& values) {
  std::vector<uint8_t> bytes(values.size() * sizeof(int32_t));
  std::memcpy(bytes.data(), values.data(), bytes.size());
  return bytes;
}

void SaveAndReport(const tflite::ModelT& model, const std::string& out_path,
                   int weight_tensor_index) {
  flatbuffers::DefaultAllocator allocator;
  flatbuffers::FlatBufferBuilder builder(65536, &allocator, false);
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

int32_t AddConv2DLayer(tflite::ModelT& model, tflite::SubGraphT& graph,
                       uint32_t opcode_conv, const std::string& dir,
                       const std::string& name, int32_t input_tid,
                       float in_scale, int oc, int kh, int kw, int ic,
                       int sh, int sw, int out_h, int out_w,
                       QuantSpec out_q, tflite::ActivationFunctionType act) {
  const auto w = ReadBytes(dir + "/" + name + "_w.i8");
  const auto b = ReadBytes(dir + "/" + name + "_b.i32");
  const auto scales = ReadFloatList(dir + "/" + name + "_s.txt");
  if (w.size() != static_cast<size_t>(oc * kh * kw * ic) ||
      b.size() != static_cast<size_t>(oc) * sizeof(int32_t) ||
      scales.size() != static_cast<size_t>(oc)) {
    throw std::runtime_error("unexpected conv2d layer size: " + name);
  }
  std::vector<int64_t> zps(oc, 0);
  std::vector<float> bscales(oc);
  for (int i = 0; i < oc; ++i) bscales[i] = in_scale * scales[i];
  const uint32_t w_buf = AddBuffer(model, w);
  const uint32_t b_buf = AddBuffer(model, b);
  const int32_t w_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeTensor(name + "_w", {oc, kh, kw, ic},
                                     tflite::TensorType_INT8, w_buf, scales,
                                     zps, 0));
  const int32_t b_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeTensor(name + "_b", {oc},
                                     tflite::TensorType_INT32, b_buf, bscales,
                                     zps, 0));
  const int32_t out_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeScalarQuantTensor(
      name + "_out", {1, out_h, out_w, oc}, tflite::TensorType_INT8, 0,
      out_q.scale, out_q.zp));
  auto op = std::make_unique<tflite::OperatorT>();
  op->opcode_index = opcode_conv;
  op->inputs = {input_tid, w_tid, b_tid};
  op->outputs = {out_tid};
  tflite::Conv2DOptionsT opt;
  opt.padding = tflite::Padding_SAME;
  opt.stride_h = sh;
  opt.stride_w = sw;
  opt.fused_activation_function = act;
  op->builtin_options.Set(std::move(opt));
  graph.operators.push_back(std::move(op));
  return out_tid;
}

int32_t AddDwConv2DLayer(tflite::ModelT& model, tflite::SubGraphT& graph,
                         uint32_t opcode_dw, const std::string& dir,
                         const std::string& name, int32_t input_tid,
                         float in_scale, int ch, int kh, int kw, int sh, int sw,
                         int out_h, int out_w, QuantSpec out_q,
                         tflite::ActivationFunctionType act) {
  const auto w = ReadBytes(dir + "/" + name + "_w.i8");
  const auto b = ReadBytes(dir + "/" + name + "_b.i32");
  const auto scales = ReadFloatList(dir + "/" + name + "_s.txt");
  if (w.size() != static_cast<size_t>(kh * kw * ch) ||
      b.size() != static_cast<size_t>(ch) * sizeof(int32_t) ||
      scales.size() != static_cast<size_t>(ch)) {
    throw std::runtime_error("unexpected dwconv2d layer size: " + name);
  }
  std::vector<int64_t> zps(ch, 0);
  std::vector<float> bscales(ch);
  for (int i = 0; i < ch; ++i) bscales[i] = in_scale * scales[i];
  const uint32_t w_buf = AddBuffer(model, w);
  const uint32_t b_buf = AddBuffer(model, b);
  const int32_t w_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeTensor(name + "_w", {1, kh, kw, ch},
                                     tflite::TensorType_INT8, w_buf, scales,
                                     zps, 3));
  const int32_t b_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeTensor(name + "_b", {ch},
                                     tflite::TensorType_INT32, b_buf, bscales,
                                     zps, 0));
  const int32_t out_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeScalarQuantTensor(
      name + "_out", {1, out_h, out_w, ch}, tflite::TensorType_INT8, 0,
      out_q.scale, out_q.zp));
  auto op = std::make_unique<tflite::OperatorT>();
  op->opcode_index = opcode_dw;
  op->inputs = {input_tid, w_tid, b_tid};
  op->outputs = {out_tid};
  tflite::DepthwiseConv2DOptionsT opt;
  opt.padding = tflite::Padding_SAME;
  opt.stride_h = sh;
  opt.stride_w = sw;
  opt.depth_multiplier = 1;
  opt.fused_activation_function = act;
  op->builtin_options.Set(std::move(opt));
  graph.operators.push_back(std::move(op));
  return out_tid;
}

int32_t AddAddLayer(tflite::SubGraphT& graph, uint32_t opcode_add,
                    const std::string& name, int32_t lhs_tid, int32_t rhs_tid,
                    int h, int w, int c, QuantSpec out_q,
                    tflite::ActivationFunctionType act) {
  const int32_t out_tid = static_cast<int32_t>(graph.tensors.size());
  graph.tensors.push_back(MakeScalarQuantTensor(
      name + "_out", {1, h, w, c}, tflite::TensorType_INT8, 0,
      out_q.scale, out_q.zp));
  auto op = std::make_unique<tflite::OperatorT>();
  op->opcode_index = opcode_add;
  op->inputs = {lhs_tid, rhs_tid};
  op->outputs = {out_tid};
  tflite::AddOptionsT opt;
  opt.fused_activation_function = act;
  op->builtin_options.Set(std::move(opt));
  graph.operators.push_back(std::move(op));
  return out_tid;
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

int BuildResNet8Backbone(const std::string& out_path, const std::string& dir) {
  auto q = ReadQuantMap(dir + "/scales.txt");
  auto getq = [&](const std::string& key) -> QuantSpec {
    auto it = q.find(key);
    if (it == q.end()) throw std::runtime_error("missing quant key: " + key);
    return it->second;
  };

  tflite::ModelT model;
  model.version = TFLITE_SCHEMA_VERSION;
  model.description = "MLPerf Tiny ResNet-8 INT8 backbone (32x32x3 -> 64)";
  const uint32_t op_conv = 0;
  const uint32_t op_add = 1;
  const uint32_t op_pool = 2;
  const uint32_t op_reshape = 3;
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_CONV_2D, 3));
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_ADD, 2));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_AVERAGE_POOL_2D, 2));
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_RESHAPE, 1));

  AddEmptyBuffer(model);  // 0
  auto graph = std::make_unique<tflite::SubGraphT>();
  graph->name = "resnet8_backbone";
  graph->inputs = {0};

  const QuantSpec q_in = getq("input");
  graph->tensors.push_back(MakeScalarQuantTensor(
      "image_32x32x3", {1, 32, 32, 3}, tflite::TensorType_INT8, 0,
      q_in.scale, q_in.zp));

  // Stem: Conv0 (3->16, 3x3, s1, ReLU) -> [1,32,32,16]
  const QuantSpec q_c0 = getq("conv0");
  const int32_t t_c0 = AddConv2DLayer(
      model, *graph, op_conv, dir, "conv0", 0, q_in.scale,
      16, 3, 3, 3, 1, 1, 32, 32, q_c0, tflite::ActivationFunctionType_RELU);

  // Block 1: 16->16, s1
  const QuantSpec q_b1c1 = getq("b1_c1");
  const QuantSpec q_b1c2 = getq("b1_c2");
  const QuantSpec q_b1out = getq("b1_out");
  const int32_t t_b1c1 = AddConv2DLayer(
      model, *graph, op_conv, dir, "b1_c1", t_c0, q_c0.scale,
      16, 3, 3, 16, 1, 1, 32, 32, q_b1c1, tflite::ActivationFunctionType_RELU);
  const int32_t t_b1c2 = AddConv2DLayer(
      model, *graph, op_conv, dir, "b1_c2", t_b1c1, q_b1c1.scale,
      16, 3, 3, 16, 1, 1, 32, 32, q_b1c2, tflite::ActivationFunctionType_NONE);
  const int32_t t_b1out = AddAddLayer(
      *graph, op_add, "b1_add", t_b1c2, t_c0, 32, 32, 16, q_b1out,
      tflite::ActivationFunctionType_RELU);

  // Block 2: 16->32, s2 + 1x1 shortcut
  const QuantSpec q_b2c1 = getq("b2_c1");
  const QuantSpec q_b2c2 = getq("b2_c2");
  const QuantSpec q_b2sc = getq("b2_sc");
  const QuantSpec q_b2out = getq("b2_out");
  const int32_t t_b2c1 = AddConv2DLayer(
      model, *graph, op_conv, dir, "b2_c1", t_b1out, q_b1out.scale,
      32, 3, 3, 16, 2, 2, 16, 16, q_b2c1, tflite::ActivationFunctionType_RELU);
  const int32_t t_b2c2 = AddConv2DLayer(
      model, *graph, op_conv, dir, "b2_c2", t_b2c1, q_b2c1.scale,
      32, 3, 3, 32, 1, 1, 16, 16, q_b2c2, tflite::ActivationFunctionType_NONE);
  const int32_t t_b2sc = AddConv2DLayer(
      model, *graph, op_conv, dir, "b2_sc", t_b1out, q_b1out.scale,
      32, 1, 1, 16, 2, 2, 16, 16, q_b2sc, tflite::ActivationFunctionType_NONE);
  const int32_t t_b2out = AddAddLayer(
      *graph, op_add, "b2_add", t_b2c2, t_b2sc, 16, 16, 32, q_b2out,
      tflite::ActivationFunctionType_RELU);

  // Block 3: 32->64, s2 + 1x1 shortcut
  const QuantSpec q_b3c1 = getq("b3_c1");
  const QuantSpec q_b3c2 = getq("b3_c2");
  const QuantSpec q_b3sc = getq("b3_sc");
  const QuantSpec q_b3out = getq("b3_out");
  const int32_t t_b3c1 = AddConv2DLayer(
      model, *graph, op_conv, dir, "b3_c1", t_b2out, q_b2out.scale,
      64, 3, 3, 32, 2, 2, 8, 8, q_b3c1, tflite::ActivationFunctionType_RELU);
  const int32_t t_b3c2 = AddConv2DLayer(
      model, *graph, op_conv, dir, "b3_c2", t_b3c1, q_b3c1.scale,
      64, 3, 3, 64, 1, 1, 8, 8, q_b3c2, tflite::ActivationFunctionType_NONE);
  const int32_t t_b3sc = AddConv2DLayer(
      model, *graph, op_conv, dir, "b3_sc", t_b2out, q_b2out.scale,
      64, 1, 1, 32, 2, 2, 8, 8, q_b3sc, tflite::ActivationFunctionType_NONE);
  const int32_t t_b3out = AddAddLayer(
      *graph, op_add, "b3_add", t_b3c2, t_b3sc, 8, 8, 64, q_b3out,
      tflite::ActivationFunctionType_RELU);

  // Global AvgPool2D(8x8, s8) -> [1,1,1,64] -> Reshape [1,64]
  const int32_t t_pool = static_cast<int32_t>(graph->tensors.size());
  graph->tensors.push_back(MakeScalarQuantTensor(
      "pool_out", {1, 1, 1, 64}, tflite::TensorType_INT8, 0,
      q_b3out.scale, q_b3out.zp));
  auto pool = std::make_unique<tflite::OperatorT>();
  pool->opcode_index = op_pool;
  pool->inputs = {t_b3out};
  pool->outputs = {t_pool};
  tflite::Pool2DOptionsT pool_opt;
  pool_opt.padding = tflite::Padding_VALID;
  pool_opt.filter_height = 8;
  pool_opt.filter_width = 8;
  pool_opt.stride_h = 8;
  pool_opt.stride_w = 8;
  pool_opt.fused_activation_function = tflite::ActivationFunctionType_NONE;
  pool->builtin_options.Set(std::move(pool_opt));
  graph->operators.push_back(std::move(pool));

  const uint32_t shape_buf = AddBuffer(model, PackInt32s({1, 64}));
  const int32_t t_shape = static_cast<int32_t>(graph->tensors.size());
  graph->tensors.push_back(MakeTensor(
      "reshape_shape", {2}, tflite::TensorType_INT32, shape_buf, {}, {}, 0));
  const int32_t t_feat = static_cast<int32_t>(graph->tensors.size());
  graph->tensors.push_back(MakeScalarQuantTensor(
      "features", {1, 64}, tflite::TensorType_INT8, 0,
      q_b3out.scale, q_b3out.zp));
  auto reshape = std::make_unique<tflite::OperatorT>();
  reshape->opcode_index = op_reshape;
  reshape->inputs = {t_pool, t_shape};
  reshape->outputs = {t_feat};
  tflite::ReshapeOptionsT reshape_opt;
  reshape_opt.new_shape = {1, 64};
  reshape->builtin_options.Set(std::move(reshape_opt));
  graph->operators.push_back(std::move(reshape));

  graph->outputs = {t_feat};
  model.subgraphs.push_back(std::move(graph));
  SaveAndReport(model, out_path, -1);
  return 0;
}

int BuildDscnnKwsBackbone(const std::string& out_path, const std::string& dir) {
  auto q = ReadQuantMap(dir + "/scales.txt");
  auto getq = [&](const std::string& key) -> QuantSpec {
    auto it = q.find(key);
    if (it == q.end()) throw std::runtime_error("missing quant key: " + key);
    return it->second;
  };

  tflite::ModelT model;
  model.version = TFLITE_SCHEMA_VERSION;
  model.description = "MLPerf Tiny DS-CNN KWS INT8 backbone (49x10x1 -> 64)";
  const uint32_t op_conv = 0;
  const uint32_t op_dw = 1;
  const uint32_t op_pool = 2;
  const uint32_t op_reshape = 3;
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_CONV_2D, 3));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_DEPTHWISE_CONV_2D, 3));
  model.operator_codes.push_back(
      MakeOpCode(tflite::BuiltinOperator_AVERAGE_POOL_2D, 2));
  model.operator_codes.push_back(MakeOpCode(tflite::BuiltinOperator_RESHAPE, 1));

  AddEmptyBuffer(model);  // 0
  auto graph = std::make_unique<tflite::SubGraphT>();
  graph->name = "dscnn_kws_backbone";
  graph->inputs = {0};

  const QuantSpec q_in = getq("input");
  graph->tensors.push_back(MakeScalarQuantTensor(
      "mfcc_49x10x1", {1, 49, 10, 1}, tflite::TensorType_INT8, 0,
      q_in.scale, q_in.zp));

  // Stem Conv0: 1->64, 10x4, stride (2,2), SAME, ReLU -> [1, 25, 5, 64]
  QuantSpec cur_q = getq("conv0");
  int32_t cur_t = AddConv2DLayer(
      model, *graph, op_conv, dir, "conv0", 0, q_in.scale,
      64, 10, 4, 1, 2, 2, 25, 5, cur_q, tflite::ActivationFunctionType_RELU);

  // 4x Depthwise-Separable Conv blocks (64ch, 3x3 DW + 1x1 PW)
  for (int b = 1; b <= 4; ++b) {
    const std::string dw_name = "ds" + std::to_string(b) + "_dw";
    const std::string pw_name = "ds" + std::to_string(b) + "_pw";
    const QuantSpec dw_q = getq(dw_name);
    const QuantSpec pw_q = getq(pw_name);
    cur_t = AddDwConv2DLayer(
        model, *graph, op_dw, dir, dw_name, cur_t, cur_q.scale,
        64, 3, 3, 1, 1, 25, 5, dw_q, tflite::ActivationFunctionType_RELU);
    cur_t = AddConv2DLayer(
        model, *graph, op_conv, dir, pw_name, cur_t, dw_q.scale,
        64, 1, 1, 64, 1, 1, 25, 5, pw_q, tflite::ActivationFunctionType_RELU);
    cur_q = pw_q;
  }

  // Global AvgPool2D(25x5, stride 25x5, VALID) -> [1, 1, 1, 64] -> Reshape [1, 64]
  const int32_t t_pool = static_cast<int32_t>(graph->tensors.size());
  graph->tensors.push_back(MakeScalarQuantTensor(
      "pool_out", {1, 1, 1, 64}, tflite::TensorType_INT8, 0,
      cur_q.scale, cur_q.zp));
  auto pool = std::make_unique<tflite::OperatorT>();
  pool->opcode_index = op_pool;
  pool->inputs = {cur_t};
  pool->outputs = {t_pool};
  tflite::Pool2DOptionsT pool_opt;
  pool_opt.padding = tflite::Padding_VALID;
  pool_opt.filter_height = 25;
  pool_opt.filter_width = 5;
  pool_opt.stride_h = 25;
  pool_opt.stride_w = 5;
  pool_opt.fused_activation_function = tflite::ActivationFunctionType_NONE;
  pool->builtin_options.Set(std::move(pool_opt));
  graph->operators.push_back(std::move(pool));

  const uint32_t shape_buf = AddBuffer(model, PackInt32s({1, 64}));
  const int32_t t_shape = static_cast<int32_t>(graph->tensors.size());
  graph->tensors.push_back(MakeTensor(
      "reshape_shape", {2}, tflite::TensorType_INT32, shape_buf, {}, {}, 0));
  const int32_t t_feat = static_cast<int32_t>(graph->tensors.size());
  graph->tensors.push_back(MakeScalarQuantTensor(
      "features", {1, 64}, tflite::TensorType_INT8, 0,
      cur_q.scale, cur_q.zp));
  auto reshape = std::make_unique<tflite::OperatorT>();
  reshape->opcode_index = op_reshape;
  reshape->inputs = {t_pool, t_shape};
  reshape->outputs = {t_feat};
  tflite::ReshapeOptionsT reshape_opt;
  reshape_opt.new_shape = {1, 64};
  reshape->builtin_options.Set(std::move(reshape_opt));
  graph->operators.push_back(std::move(reshape));

  graph->outputs = {t_feat};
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
      std::cerr << "usage: model_builder <head|resnet8_backbone|dscnn_kws_backbone> ...\n";
      return 2;
    }
    const std::string mode = argv[1];
    if (mode == "head" && (argc == 10 || argc == 11)) {
      const float logit_scale = argc == 11 ? std::stof(argv[10]) : (1.0f / 16.0f);
      return BuildHead(argv[2], argv[3], argv[4], std::stof(argv[5]),
                       std::stoi(argv[6]), std::stoi(argv[7]),
                       std::stof(argv[8]), std::stoll(argv[9]), logit_scale);
    }
    if (mode == "resnet8_backbone" && argc == 4) {
      return BuildResNet8Backbone(argv[2], argv[3]);
    }
    if (mode == "dscnn_kws_backbone" && argc == 4) {
      return BuildDscnnKwsBackbone(argv[2], argv[3]);
    }
    std::cerr << "invalid arguments for mode: " << mode << " (argc=" << argc << ")\n";
    return 2;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
