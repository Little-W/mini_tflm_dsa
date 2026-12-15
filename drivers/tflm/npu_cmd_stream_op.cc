/* SPDX-License-Identifier: Apache-2.0 */
#include "npu_cmd_stream_op.h"

#include <stdint.h>
#include <string.h>

#include "dsa_cmd_stream.h"
#include "dsa_conv.h"
#include "dsa_prepared.h"
#include "dsa_softmax.h"
#include "dsa_vector.h"
#include "tensorflow/lite/kernels/internal/quantization_util.h"
#include "tensorflow/lite/kernels/internal/types.h"
#include "tensorflow/lite/micro/kernels/kernel_util.h"
#include "tensorflow/lite/micro/kernels/nmsis_nn/prepared.h"
#include "tensorflow/lite/micro/kernels/softmax_vce.h"
#include "tensorflow/lite/micro/micro_context.h"
#include "tensorflow/lite/schema/schema_generated.h"

namespace tflite {
namespace npu_cmd_stream {
namespace {

constexpr uint32_t kMaxPatchSites = 8u;
constexpr uint32_t kInvalidOff = 0xFFFFFFFFu;
constexpr uint32_t kMaxCmdsPerLayer = 44u;

struct PatchSite {
  uint32_t cmd_idx;
  uint32_t byte_off;
};

struct OpData {
  uint64_t* cmds;
  uint32_t cmd_count;
  uint32_t last_in_addr;
  uint32_t last_out_addr;
  uint32_t in_patch_count;
  uint32_t out_patch_count;
  PatchSite in_patches[kMaxPatchSites];
  PatchSite out_patches[kMaxPatchSites];
  const TfLiteEvalTensor* eval_input;
  TfLiteEvalTensor* eval_output;
};

OpData* g_last_prepared_op_data = nullptr;

uintptr_t AlignUp(uintptr_t v, uintptr_t align) {
  return (v + align - 1u) & ~(align - 1u);
}

void* Init(TfLiteContext* context, const char* /*buffer*/, size_t /*length*/) {
  void* raw = context->AllocatePersistentBuffer(context, sizeof(OpData));
  if (raw != nullptr) {
    memset(raw, 0, sizeof(OpData));
  }
  return raw;
}

TfLiteStatus AddPatch(PatchSite* list, uint32_t* count, uint32_t cmd_idx,
                      uint32_t byte_off) {
  if (*count >= kMaxPatchSites) {
    return kTfLiteError;
  }
  list[*count].cmd_idx = cmd_idx;
  list[*count].byte_off = byte_off;
  ++(*count);
  return kTfLiteOk;
}

// Fast-path NPUC v2 Prepare: ZERO on-chip layer scheduling, tiling search,
// weight packing, quantization math, or command-stream synthesis.
// Simply copies the pre-baked 64-bit Plan C command stream from the appended
// model blob and patches the compact NpuCmdReloc table.
TfLiteStatus PrepareV2(TfLiteContext* context, TfLiteNode* node, OpData* data,
                       const uint8_t* raw_opt, size_t opt_size,
                       const uint8_t* blob, size_t blob_size) {
  if (opt_size < sizeof(NpuCmdStreamPlanHeaderV2)) {
    return kTfLiteError;
  }
  NpuCmdStreamPlanHeaderV2 hdr2 = {};
  memcpy(&hdr2, raw_opt, sizeof(hdr2));
  if (hdr2.magic != kPlanMagic || hdr2.version != kPlanVersionV2 ||
      hdr2.num_layers == 0u || hdr2.num_cmds == 0u) {
    return kTfLiteError;
  }
  if (hdr2.blob_header_off > blob_size ||
      blob_size - hdr2.blob_header_off < sizeof(NpuCmdStreamBlobHeaderV2)) {
    return kTfLiteError;
  }

  const uint8_t* v2_base = blob + hdr2.blob_header_off;
  const size_t v2_avail = blob_size - hdr2.blob_header_off;
  NpuCmdStreamBlobHeaderV2 bhdr = {};
  memcpy(&bhdr, v2_base, sizeof(bhdr));
  if (bhdr.magic != kPlanMagic || bhdr.version != kPlanVersionV2 ||
      bhdr.num_cmds != hdr2.num_cmds || bhdr.num_relocs != hdr2.num_relocs) {
    return kTfLiteError;
  }

  const size_t reloc_bytes = static_cast<size_t>(bhdr.num_relocs) * sizeof(NpuCmdReloc);
  const size_t cmd_bytes = static_cast<size_t>(bhdr.num_cmds) * sizeof(uint64_t);
  if (bhdr.reloc_off > v2_avail || v2_avail - bhdr.reloc_off < reloc_bytes ||
      bhdr.cmd_off > v2_avail || v2_avail - bhdr.cmd_off < cmd_bytes) {
    return kTfLiteError;
  }

  uint32_t scratch_base = 0u;
  if (bhdr.scratch_bytes > 0u) {
    void* scratch_raw =
        context->AllocatePersistentBuffer(context, bhdr.scratch_bytes + 64u);
    TF_LITE_ENSURE(context, scratch_raw != nullptr);
    scratch_base = static_cast<uint32_t>(
        AlignUp(reinterpret_cast<uintptr_t>(scratch_raw), 64u));
  }

  void* cmd_raw = context->AllocatePersistentBuffer(context, cmd_bytes + 8u);
  TF_LITE_ENSURE(context, cmd_raw != nullptr);
  data->cmds = reinterpret_cast<uint64_t*>(
      AlignUp(reinterpret_cast<uintptr_t>(cmd_raw), 8u));
  memcpy(data->cmds, v2_base + bhdr.cmd_off, cmd_bytes);

  const uint32_t blob_base = static_cast<uint32_t>(reinterpret_cast<uintptr_t>(blob));
  const uint8_t* reloc_ptr = v2_base + bhdr.reloc_off;
  for (uint32_t i = 0u; i < bhdr.num_relocs; ++i) {
    NpuCmdReloc r = {};
    memcpy(&r, reloc_ptr + static_cast<size_t>(i) * sizeof(NpuCmdReloc), sizeof(r));
    if (r.cmd_idx >= bhdr.num_cmds) {
      return kTfLiteError;
    }
    switch (r.target_kind) {
      case kRelocWeightsBlob:
        dsa_cmd_patch_data(data->cmds, r.cmd_idx, blob_base + r.offset);
        break;
      case kRelocScratchArena:
        dsa_cmd_patch_data(data->cmds, r.cmd_idx, scratch_base + r.offset);
        break;
      case kRelocGraphIn:
        TF_LITE_ENSURE_STATUS(
            AddPatch(data->in_patches, &data->in_patch_count, r.cmd_idx, r.offset));
        break;
      case kRelocGraphOut:
        TF_LITE_ENSURE_STATUS(
            AddPatch(data->out_patches, &data->out_patch_count, r.cmd_idx, r.offset));
        break;
      default:
        return kTfLiteError;
    }
  }

  data->cmd_count = bhdr.num_cmds;
  data->eval_input = micro::GetEvalInput(context, node, 0);
  data->eval_output = micro::GetEvalOutput(context, node, 0);
  TF_LITE_ENSURE(context, data->eval_input != nullptr &&
                              data->eval_output != nullptr);
  g_last_prepared_op_data = data;
  return kTfLiteOk;
}

TfLiteStatus Prepare(TfLiteContext* context, TfLiteNode* node) {
  if (!dsa_cmd_stream_supported()) {
    return kTfLiteError;
  }
  TF_LITE_ENSURE(context, node != nullptr && node->user_data != nullptr);
  TF_LITE_ENSURE(context, node->custom_initial_data != nullptr);
  TF_LITE_ENSURE(context,
                 node->custom_initial_data_size >=
                     static_cast<int>(sizeof(NpuCmdStreamPlanHeader)));
  TF_LITE_ENSURE(context, node->inputs != nullptr && node->inputs->size >= 2);
  TF_LITE_ENSURE(context, node->outputs != nullptr && node->outputs->size >= 1);

  auto* data = static_cast<OpData*>(node->user_data);
  memset(data, 0, sizeof(OpData));

  const auto* raw_opt = static_cast<const uint8_t*>(node->custom_initial_data);
  const size_t opt_size = static_cast<size_t>(node->custom_initial_data_size);
  NpuCmdStreamPlanHeader hdr = {};
  memcpy(&hdr, raw_opt, sizeof(hdr));
  if (hdr.magic != kPlanMagic || hdr.num_layers == 0u) {
    return kTfLiteError;
  }

  MicroContext* micro_context = GetMicroContext(context);
  TfLiteTensor* const_blob_tensor =
      micro_context->AllocateTempInputTensor(node, 1);
  TF_LITE_ENSURE(context, const_blob_tensor != nullptr);
  const uint8_t* blob =
      reinterpret_cast<const uint8_t*>(const_blob_tensor->data.raw_const);
  const size_t blob_size = const_blob_tensor->bytes;
  if (blob == nullptr) {
    micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
    return kTfLiteError;
  }

  if (hdr.version == kPlanVersionV2) {
    const TfLiteStatus st =
        PrepareV2(context, node, data, raw_opt, opt_size, blob, blob_size);
    micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
    return st;
  }

  if (hdr.version != kPlanVersion) {
    micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
    return kTfLiteError;
  }

  const size_t expected_opt_size =
      sizeof(NpuCmdStreamPlanHeader) +
      static_cast<size_t>(hdr.num_layers) * sizeof(NpuCmdStreamLayerDesc);
  if (opt_size < expected_opt_size) {
    micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
    return kTfLiteError;
  }

  // Legacy v1 path: allocate persistent 64-byte-aligned ping-pong scratch
  // buffer and prepare every layer on-chip.
  uint32_t scratch_base = 0u;
  if (hdr.scratch_bytes > 0u) {
    void* scratch_raw =
        context->AllocatePersistentBuffer(context, hdr.scratch_bytes + 64u);
    TF_LITE_ENSURE(context, scratch_raw != nullptr);
    scratch_base = static_cast<uint32_t>(
        AlignUp(reinterpret_cast<uintptr_t>(scratch_raw), 64u));
  }

  // Allocate persistent 8-byte-aligned command stream buffer.
  const uint32_t cmd_capacity = hdr.num_layers * kMaxCmdsPerLayer + 4u;
  void* cmd_raw = context->AllocatePersistentBuffer(
      context, cmd_capacity * sizeof(uint64_t) + 8u);
  TF_LITE_ENSURE(context, cmd_raw != nullptr);
  data->cmds = reinterpret_cast<uint64_t*>(
      AlignUp(reinterpret_cast<uintptr_t>(cmd_raw), 8u));

  dsa_cmd_builder_t builder = {};
  dsa_cmd_builder_init(&builder, data->cmds, cmd_capacity);

  const uint8_t* layer_ptr = raw_opt + sizeof(NpuCmdStreamPlanHeader);
  for (uint32_t i = 0; i < hdr.num_layers; ++i) {
    NpuCmdStreamLayerDesc desc = {};
    memcpy(&desc, layer_ptr + i * sizeof(NpuCmdStreamLayerDesc), sizeof(desc));

    const uint32_t in_addr =
        (desc.in_buf_kind == kBufScratch) ? (scratch_base + desc.in_off) : 0u;
    const uint32_t out_addr =
        (desc.out_buf_kind == kBufScratch) ? (scratch_base + desc.out_off) : 0u;

    uint32_t lhs_idx = kInvalidOff;
    uint32_t conv_in_idx = kInvalidOff;
    uint32_t dst_idx = kInvalidOff;

    if (desc.kind == kLayerConv2d) {
      int32_t* mult = static_cast<int32_t*>(context->AllocatePersistentBuffer(
          context, static_cast<size_t>(desc.out_c) * sizeof(int32_t)));
      int32_t* shift = static_cast<int32_t*>(context->AllocatePersistentBuffer(
          context, static_cast<size_t>(desc.out_c) * sizeof(int32_t)));
      TF_LITE_ENSURE(context, mult != nullptr && shift != nullptr);
      const float* filt_scales =
          reinterpret_cast<const float*>(blob + desc.scale_off);
      for (uint32_t c = 0; c < desc.out_c; ++c) {
        const float w_scale =
            desc.per_channel ? filt_scales[c] : filt_scales[0];
        const double eff_scale = static_cast<double>(desc.in_scale) *
                                 static_cast<double>(w_scale) /
                                 static_cast<double>(desc.out_scale);
        int s = 0;
        QuantizeMultiplier(eff_scale, &mult[c], &s);
        shift[c] = s;
      }

      dsa_conv_s8_config_t cfg = {};
      cfg.filter_base =
          nmsis_nn::PreparedAddress(blob + desc.filter_off);
      cfg.bias_base = (desc.bias_off != kInvalidOff)
                          ? nmsis_nn::PreparedAddress(blob + desc.bias_off)
                          : 0u;
      cfg.multiplier_base = nmsis_nn::PreparedAddress(mult);
      cfg.shift_base = nmsis_nn::PreparedAddress(shift);
      cfg.input_h = desc.in_h;
      cfg.input_w = desc.in_w;
      cfg.input_c = cfg.group_c = desc.in_c;
      cfg.kernel_h = desc.k_h;
      cfg.kernel_w = desc.k_w;
      cfg.output_h = desc.out_h;
      cfg.output_w = desc.out_w;
      cfg.output_channels = cfg.dst_row_stride = desc.out_c;
      cfg.stride_h = desc.stride_h;
      cfg.stride_w = desc.stride_w;
      cfg.dilation_h = 1u;
      cfg.dilation_w = 1u;
      cfg.pad_top = desc.pad_top;
      cfg.pad_left = desc.pad_left;
      cfg.input_offset = -desc.in_zp;
      cfg.output_offset = desc.out_zp;
      cfg.activation_min = desc.act_min;
      cfg.activation_max = desc.act_max;
      cfg.dataflow_mode = DSA_NN_CONV_DATAFLOW_MODE;
      cfg.rhs_tile_packed = nmsis_nn::PreparedPackWeights(
          context, blob + desc.filter_off, cfg.output_channels,
          cfg.kernel_h * cfg.kernel_w * cfg.group_c, &cfg.filter_base);

      dsa_prepared_t prep = {};
      if (dsa_prepare_conv_s8(&prep, &cfg) != DSA_SUCCESS ||
          !dsa_cmd_builder_emit_prepared(&builder, &prep, in_addr, out_addr,
                                         &lhs_idx, &conv_in_idx, &dst_idx)) {
        micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
        return kTfLiteError;
      }
    } else if (desc.kind == kLayerMaxPool2d) {
      dsa_vector_config_t cfg = {};
      cfg.operation = DSA_VECTOR_OP_MAXPOOL_S8;
      cfg.input_h = desc.in_h;
      cfg.input_w = desc.in_w;
      cfg.input_c = desc.in_c;
      cfg.output_h = desc.out_h;
      cfg.output_w = desc.out_w;
      cfg.kernel_h = desc.k_h;
      cfg.kernel_w = desc.k_w;
      cfg.stride_h = desc.stride_h;
      cfg.stride_w = desc.stride_w;
      cfg.dilation_h = 1u;
      cfg.dilation_w = 1u;
      cfg.pad_top = desc.pad_top;
      cfg.pad_left = desc.pad_left;
      cfg.activation_min = desc.act_min;
      cfg.activation_max = desc.act_max;

      dsa_prepared_t prep = {};
      if (dsa_prepare_spatial_s8(&prep, &cfg) != DSA_SUCCESS ||
          !dsa_cmd_builder_emit_prepared(&builder, &prep, in_addr, out_addr,
                                         &lhs_idx, &conv_in_idx, &dst_idx)) {
        micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
        return kTfLiteError;
      }
    } else if (desc.kind == kLayerFullyConnected) {
      dsa_prepared_matmul_s8_config_t cfg = {};
      cfg.filter_base =
          nmsis_nn::PreparedAddress(blob + desc.filter_off);
      cfg.bias_base = (desc.bias_off != kInvalidOff)
                          ? nmsis_nn::PreparedAddress(blob + desc.bias_off)
                          : 0u;
      cfg.rows = desc.in_h;
      cfg.depth = cfg.input_stride = cfg.filter_stride = desc.in_c;
      cfg.channels = cfg.output_stride = desc.out_c;
      cfg.per_channel = desc.per_channel;
      cfg.input_offset = -desc.in_zp;
      cfg.filter_offset = -desc.filter_zp;
      cfg.output_offset = desc.out_zp;
      cfg.activation_min = desc.act_min;
      cfg.activation_max = desc.act_max;
      cfg.dataflow_mode = DSA_SCHEDULE_AUTO;

      const float* filt_scales =
          reinterpret_cast<const float*>(blob + desc.scale_off);
      if (desc.per_channel) {
        int32_t* mult = static_cast<int32_t*>(context->AllocatePersistentBuffer(
            context, static_cast<size_t>(desc.out_c) * sizeof(int32_t)));
        int32_t* shift =
            static_cast<int32_t*>(context->AllocatePersistentBuffer(
                context, static_cast<size_t>(desc.out_c) * sizeof(int32_t)));
        TF_LITE_ENSURE(context, mult != nullptr && shift != nullptr);
        for (uint32_t c = 0; c < desc.out_c; ++c) {
          const double eff_scale = static_cast<double>(desc.in_scale) *
                                   static_cast<double>(filt_scales[c]) /
                                   static_cast<double>(desc.out_scale);
          int s = 0;
          QuantizeMultiplier(eff_scale, &mult[c], &s);
          shift[c] = s;
        }
        cfg.multiplier_base = nmsis_nn::PreparedAddress(mult);
        cfg.shift_base = nmsis_nn::PreparedAddress(shift);
      } else {
        const double eff_scale = static_cast<double>(desc.in_scale) *
                                 static_cast<double>(filt_scales[0]) /
                                 static_cast<double>(desc.out_scale);
        int s = 0;
        QuantizeMultiplier(eff_scale, &cfg.multiplier, &s);
        cfg.shift = s;
      }

      cfg.rhs_tile_packed = nmsis_nn::PreparedPackWeights(
          context, blob + desc.filter_off, cfg.channels, cfg.depth,
          &cfg.filter_base);

      dsa_prepared_t prep = {};
      if (dsa_prepare_matmul_s8(&prep, &cfg) != DSA_SUCCESS ||
          !dsa_cmd_builder_emit_prepared(&builder, &prep, in_addr, out_addr,
                                         &lhs_idx, &conv_in_idx, &dst_idx)) {
        micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
        return kTfLiteError;
      }
    } else if (desc.kind == kLayerSoftmax) {
      constexpr int kScaledDiffIntegerBits = 5;
      SoftmaxParams sp = {};
      int input_left_shift = 0;
      PreprocessSoftmaxScaling(static_cast<double>(desc.beta),
                               static_cast<double>(desc.in_scale),
                               kScaledDiffIntegerBits, &sp.input_multiplier,
                               &input_left_shift);
      sp.input_left_shift = input_left_shift;
      sp.diff_min =
          -1.0 * CalculateInputRadius(kScaledDiffIntegerBits, input_left_shift);

      int32_t* lut = static_cast<int32_t*>(context->AllocatePersistentBuffer(
          context, DSA_SOFTMAX_LUT_ENTRIES * sizeof(int32_t)));
      TF_LITE_ENSURE(context, lut != nullptr);
      PopulateSoftmaxVceTable(sp, lut);

      dsa_softmax_plan_t splan = {};
      if (dsa_softmax_prepare(&splan, desc.in_c, lut) != DSA_SUCCESS ||
          !dsa_cmd_builder_emit_softmax(&builder, &splan, desc.in_h, in_addr,
                                        out_addr, &lhs_idx, &dst_idx)) {
        micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
        return kTfLiteError;
      }
    } else {
      micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);
      return kTfLiteError;
    }

    if (desc.in_buf_kind == kBufGraphIn) {
      if (lhs_idx != kInvalidOff) {
        TF_LITE_ENSURE_STATUS(AddPatch(data->in_patches, &data->in_patch_count,
                                       lhs_idx, desc.in_off));
      }
      if (conv_in_idx != kInvalidOff) {
        TF_LITE_ENSURE_STATUS(AddPatch(data->in_patches, &data->in_patch_count,
                                       conv_in_idx, desc.in_off));
      }
    }
    if (desc.out_buf_kind == kBufGraphOut && dst_idx != kInvalidOff) {
      TF_LITE_ENSURE_STATUS(AddPatch(data->out_patches, &data->out_patch_count,
                                     dst_idx, desc.out_off));
    }
  }

  micro_context->DeallocateTempTfLiteTensor(const_blob_tensor);

  if (!dsa_cmd_builder_finish(&builder)) {
    return kTfLiteError;
  }

  data->cmd_count = builder.count;
  data->eval_input = micro::GetEvalInput(context, node, 0);
  data->eval_output = micro::GetEvalOutput(context, node, 0);
  TF_LITE_ENSURE(context, data->eval_input != nullptr &&
                              data->eval_output != nullptr);
  g_last_prepared_op_data = data;
  return kTfLiteOk;
}

inline void PatchAddressesIfChanged(OpData* data) {
  const uint32_t in_addr =
      static_cast<uint32_t>(reinterpret_cast<uintptr_t>(data->eval_input->data.raw));
  const uint32_t out_addr =
      static_cast<uint32_t>(reinterpret_cast<uintptr_t>(data->eval_output->data.raw));

  if (in_addr != data->last_in_addr) {
    for (uint32_t i = 0; i < data->in_patch_count; ++i) {
      dsa_cmd_patch_data(data->cmds, data->in_patches[i].cmd_idx,
                         in_addr + data->in_patches[i].byte_off);
    }
    data->last_in_addr = in_addr;
  }
  if (out_addr != data->last_out_addr) {
    for (uint32_t i = 0; i < data->out_patch_count; ++i) {
      dsa_cmd_patch_data(data->cmds, data->out_patches[i].cmd_idx,
                         out_addr + data->out_patches[i].byte_off);
    }
    data->last_out_addr = out_addr;
  }
}

inline TfLiteStatus EvalOpData(OpData* data) {
  PatchAddressesIfChanged(data);
  const uint32_t err = dsa_cmd_stream_execute(data->cmds, data->cmd_count);
  return (err == 0u) ? kTfLiteOk : kTfLiteError;
}

TfLiteStatus Eval(TfLiteContext* /*context*/, TfLiteNode* node) {
  auto* data = static_cast<OpData*>(node->user_data);
  return EvalOpData(data);
}

}  // namespace

const TFLMRegistration* Register_NPU_CMD_STREAM() {
  static TFLMRegistration r = {};
  r.init = Init;
  r.prepare = Prepare;
  r.invoke = Eval;
  return &r;
}

bool TryInitFastInvoke(const void* flatbuffer_model, FastInvokeHandle* handle) {
  if (flatbuffer_model == nullptr || handle == nullptr) {
    return false;
  }
  handle->op_data = nullptr;

  const auto* model = static_cast<const tflite::Model*>(flatbuffer_model);
  if (model->subgraphs() == nullptr || model->subgraphs()->size() != 1u ||
      model->operator_codes() == nullptr) {
    return false;
  }
  const tflite::SubGraph* sg = model->subgraphs()->Get(0);
  if (sg == nullptr || sg->operators() == nullptr ||
      sg->operators()->size() != 1u) {
    return false;
  }
  const tflite::Operator* op = sg->operators()->Get(0);
  if (op == nullptr || op->opcode_index() >= model->operator_codes()->size()) {
    return false;
  }
  const tflite::OperatorCode* opcode =
      model->operator_codes()->Get(op->opcode_index());
  if (opcode == nullptr ||
      opcode->builtin_code() != tflite::BuiltinOperator_CUSTOM ||
      opcode->custom_code() == nullptr ||
      strcmp(opcode->custom_code()->c_str(), "NPU_CMD_STREAM") != 0) {
    return false;
  }

  OpData* data = g_last_prepared_op_data;
  if (data == nullptr || data->cmds == nullptr || data->cmd_count == 0u ||
      data->eval_input == nullptr || data->eval_output == nullptr) {
    return false;
  }
  if (data->eval_input->data.raw != nullptr &&
      data->eval_output->data.raw != nullptr) {
    PatchAddressesIfChanged(data);
  }
  handle->op_data = data;
  return true;
}

TfLiteStatus FastInvoke(const FastInvokeHandle& handle) {
  if (handle.op_data == nullptr) {
    return kTfLiteError;
  }
  return EvalOpData(static_cast<OpData*>(handle.op_data));
}

}  // namespace npu_cmd_stream
}  // namespace tflite
