/* Copyright 2025 The TensorFlow Authors. All Rights Reserved.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
==============================================================================*/

#include <cstdint>

#include "tensorflow/lite/micro/micro_interpreter_graph.h"

#include "flatbuffers/flatbuffers.h"  // from @flatbuffers
#include "tensorflow/lite/c/common.h"
#include "tensorflow/lite/kernels/internal/compatibility.h"
#include "tensorflow/lite/micro/flatbuffer_utils.h"
#include "tensorflow/lite/micro/memory_helpers.h"
#include "tensorflow/lite/micro/micro_context.h"
#include "tensorflow/lite/micro/micro_log.h"

#if defined(TFLM_SOC_PROGRESS)
extern "C" void picosoc_uart_put_u32(uint32_t value);
extern "C" void picosoc_uart_puts(const char* value);
#endif
#include "tensorflow/lite/micro/micro_profiler.h"
#include "tensorflow/lite/schema/schema_generated.h"
#if defined(NMSIS_NN)
#include "tensorflow/lite/micro/kernels/nmsis_nn/prepared.h"
#endif

#ifdef USE_TFLM_COMPRESSION

#include "tensorflow/lite/micro/micro_context.h"

#endif  // USE_TFLM_COMPRESSION

namespace tflite {
namespace {

const char* OpNameFromRegistration(const TFLMRegistration* registration) {
  if (registration->builtin_code == BuiltinOperator_CUSTOM) {
    return registration->custom_name;
  } else {
    return EnumNameBuiltinOperator(BuiltinOperator(registration->builtin_code));
  }
}

}  // namespace

MicroInterpreterGraph::MicroInterpreterGraph(
    TfLiteContext* context, const Model* model, MicroAllocator* allocator,
    MicroResourceVariables* resource_variables)
    : context_(context),
      model_(model),
      allocator_(allocator),
      current_subgraph_index_(0),
      current_operator_index_(0),
      resource_variables_(resource_variables) {
  if (model != nullptr) {
    subgraphs_ = model->subgraphs();
  }
}

MicroInterpreterGraph::~MicroInterpreterGraph() {}

TfLiteStatus MicroInterpreterGraph::InitSubgraphs() {
  int previous_subgraph_idx = current_subgraph_index_;
  uint32_t previous_operator_idx = current_operator_index_;

  for (size_t subgraph_idx = 0; subgraph_idx < subgraphs_->size();
       subgraph_idx++) {
    current_subgraph_index_ = subgraph_idx;
    uint32_t operators_size = NumSubgraphOperators(model_, subgraph_idx);
    for (current_operator_index_ = 0; current_operator_index_ < operators_size;
         ++current_operator_index_) {
      TfLiteNode* node = &(subgraph_allocations_[subgraph_idx]
                               .node_and_registrations[current_operator_index_]
                               .node);
      const TFLMRegistration* registration =
          subgraph_allocations_[subgraph_idx]
              .node_and_registrations[current_operator_index_]
              .registration;
      size_t init_data_size;
      const char* init_data;
      if (registration->builtin_code == BuiltinOperator_CUSTOM) {
        init_data = reinterpret_cast<const char*>(node->custom_initial_data);
        init_data_size = node->custom_initial_data_size;
      } else {
        init_data = reinterpret_cast<const char*>(node->builtin_data);
        init_data_size = 0;
      }
      if (registration->init) {
        node->user_data =
            registration->init(context_, init_data, init_data_size);
      }
    }
  }
  current_subgraph_index_ = previous_subgraph_idx;
  current_operator_index_ = previous_operator_idx;

  return kTfLiteOk;
}

TfLiteStatus MicroInterpreterGraph::PrepareSubgraphs() {
  int previous_subgraph_idx = current_subgraph_index_;
  uint32_t previous_operator_idx = current_operator_index_;
  for (size_t subgraph_idx = 0; subgraph_idx < subgraphs_->size();
       subgraph_idx++) {
    current_subgraph_index_ = subgraph_idx;
    uint32_t operators_size = NumSubgraphOperators(model_, subgraph_idx);
    for (current_operator_index_ = 0; current_operator_index_ < operators_size;
         ++current_operator_index_) {
      TfLiteNode* node = &(subgraph_allocations_[subgraph_idx]
                               .node_and_registrations[current_operator_index_]
                               .node);
      const TFLMRegistration* registration =
          subgraph_allocations_[subgraph_idx]
              .node_and_registrations[current_operator_index_]
              .registration;
      if (registration->prepare != nullptr) {
        TfLiteStatus prepare_status = registration->prepare(context_, node);
        if (prepare_status != kTfLiteOk) {
          MicroPrintf("Node %s (number %df) failed to prepare with status %d",
                      OpNameFromRegistration(registration),
                      current_operator_index_, prepare_status);
          return kTfLiteError;
        }
#ifdef USE_TFLM_COMPRESSION
        GetMicroContext(context_)->ResetDecompressionMemoryAllocations();
#endif  // USE_TFLM_COMPRESSION
      }
      allocator_->FinishPrepareNodeAllocations(
          /*node_id=*/current_operator_index_);
    }
  }
  current_subgraph_index_ = previous_subgraph_idx;
  current_operator_index_ = previous_operator_idx;
  return kTfLiteOk;
}

TfLiteStatus MicroInterpreterGraph::ResetSubgraphs() {
  int previous_subgraph_idx = current_subgraph_index_;
  uint32_t previous_operator_idx = current_operator_index_;

  for (size_t subgraph_idx = 0; subgraph_idx < subgraphs_->size();
       subgraph_idx++) {
    current_subgraph_index_ = subgraph_idx;
    uint32_t operators_size = NumSubgraphOperators(model_, subgraph_idx);
    for (current_operator_index_ = 0; current_operator_index_ < operators_size;
         ++current_operator_index_) {
      TfLiteNode* node = &(subgraph_allocations_[subgraph_idx]
                               .node_and_registrations[current_operator_index_]
                               .node);
      const TFLMRegistration* registration =
          subgraph_allocations_[subgraph_idx]
              .node_and_registrations[current_operator_index_]
              .registration;
      // registration is allocated outside the interpreter, so double check to
      // make sure it's not nullptr;
      if (registration != nullptr && registration->reset != nullptr) {
        registration->reset(context_, node->user_data);
      }
    }
  }
  current_subgraph_index_ = previous_subgraph_idx;
  current_operator_index_ = previous_operator_idx;

  return kTfLiteOk;
}

TfLiteStatus MicroInterpreterGraph::FreeSubgraphs() {
  int previous_subgraph_idx = current_subgraph_index_;
  uint32_t previous_operator_idx = current_operator_index_;

  for (size_t subgraph_idx = 0; subgraph_idx < subgraphs_->size();
       subgraph_idx++) {
    current_subgraph_index_ = subgraph_idx;
    uint32_t operators_size = NumSubgraphOperators(model_, subgraph_idx);
    for (current_operator_index_ = 0; current_operator_index_ < operators_size;
         ++current_operator_index_) {
      TfLiteNode* node = &(subgraph_allocations_[subgraph_idx]
                               .node_and_registrations[current_operator_index_]
                               .node);
      const TFLMRegistration* registration =
          subgraph_allocations_[subgraph_idx]
              .node_and_registrations[current_operator_index_]
              .registration;
      // registration is allocated outside the interpreter, so double check to
      // make sure it's not nullptr;
      if (registration != nullptr && registration->free != nullptr) {
        registration->free(context_, node->user_data);
      }
    }
  }
  current_subgraph_index_ = previous_subgraph_idx;
  current_operator_index_ = previous_operator_idx;

  return kTfLiteOk;
}

__attribute__((section(".text.tflm_hot")))
TfLiteStatus MicroInterpreterGraph::InvokeSubgraph(int subgraph_idx) {
  int previous_subgraph_idx = current_subgraph_index_;
  uint32_t previous_operator_idx = current_operator_index_;
  current_subgraph_index_ = subgraph_idx;

  if (__builtin_expect(static_cast<size_t>(subgraph_idx) >= subgraphs_->size(), 0)) {
    MicroPrintf("Accessing subgraph %d but only %d subgraphs found",
                subgraph_idx, subgraphs_->size());
    return kTfLiteError;
  }
  const uint32_t operators_size = NumSubgraphOperators(model_, subgraph_idx);
  NodeAndRegistration* node_and_registrations =
      subgraph_allocations_[subgraph_idx].node_and_registrations;
  TfLiteContext* const context = context_;
  MicroAllocator* const allocator = allocator_;
  NodeAndRegistration* entry = node_and_registrations;
  for (uint32_t op_idx = 0; op_idx < operators_size; ++op_idx, ++entry) {
    current_operator_index_ = op_idx;
    TfLiteNode* node = &entry->node;
    const TFLMRegistration* registration = entry->registration;

// This ifdef is needed (even though ScopedMicroProfiler itself is a no-op with
// -DTF_LITE_STRIP_ERROR_STRINGS) because the function OpNameFromRegistration is
// only defined for builds with the error strings.
#if !defined(TF_LITE_STRIP_ERROR_STRINGS)
    ScopedMicroProfiler scoped_profiler(
        OpNameFromRegistration(registration),
        reinterpret_cast<MicroProfilerInterface*>(context->profiler));
#endif

    TFLITE_DCHECK(registration->invoke);
    TfLiteStatus invoke_status = registration->invoke(context, node);
#ifdef USE_TFLM_COMPRESSION
    GetMicroContext(context)->ResetDecompressionMemoryAllocations();
#endif  // USE_TFLM_COMPRESSION

    // Only invoke the virtual temp reset when a kernel actually allocated
    // temporary arena buffers during Invoke().
    if (__builtin_expect(allocator->HasTempAllocations(), 0)) {
      allocator->ResetTempAllocations();
    }

    if (__builtin_expect(invoke_status != kTfLiteOk, 0)) {
#if defined(TFLM_SOC_PROGRESS)
      picosoc_uart_puts("[tflm_node_error] index=");
      picosoc_uart_put_u32(current_operator_index_);
      picosoc_uart_puts(" status=");
      picosoc_uart_put_u32(static_cast<uint32_t>(invoke_status));
      picosoc_uart_puts("\n");
#endif
      if (invoke_status != kTfLiteAbort) {
        MicroPrintf("Node %s (number %d) failed to invoke with status %d",
                    OpNameFromRegistration(registration),
                    current_operator_index_, invoke_status);
      }
      return invoke_status;
    }
  }
  current_subgraph_index_ = previous_subgraph_idx;
  current_operator_index_ = previous_operator_idx;
  return kTfLiteOk;
}

TfLiteStatus MicroInterpreterGraph::ResetVariableTensors() {
  for (size_t subgraph_idx = 0; subgraph_idx < subgraphs_->size();
       subgraph_idx++) {
    const SubGraph* subgraph = (*subgraphs_)[subgraph_idx];
    for (size_t i = 0; i < subgraph->tensors()->size(); ++i) {
      auto* tensor = subgraph->tensors()->Get(i);
      if (tensor->is_variable()) {
        size_t buffer_size;
        TF_LITE_ENSURE_STATUS(TfLiteEvalTensorByteLength(
            &subgraph_allocations_[subgraph_idx].tensors[i], &buffer_size));

        int value = 0;
        if (tensor->type() == tflite::TensorType_INT8) {
          value = tensor->quantization()->zero_point()->Get(0);
        }
        memset(subgraph_allocations_[subgraph_idx].tensors[i].data.raw, value,
               buffer_size);
      }
    }
  }
  if (resource_variables_ != nullptr) {
    resource_variables_->ResetAll();
  }

  return kTfLiteOk;
}

int MicroInterpreterGraph::NumSubgraphs() {
  return model_->subgraphs()->size();
}

void MicroInterpreterGraph::SetSubgraphAllocations(
    SubgraphAllocations* subgraph_allocations) {
  subgraph_allocations_ = subgraph_allocations;
}

size_t MicroInterpreterGraph::NumSubgraphInputs(int subgraph_idx) {
  return model_->subgraphs()->Get(subgraph_idx)->inputs()->size();
}

TfLiteEvalTensor* MicroInterpreterGraph::GetSubgraphInput(int subgraph_idx,
                                                          int input_idx) {
  int tensor_idx =
      model_->subgraphs()->Get(subgraph_idx)->inputs()->Get(input_idx);
  return &subgraph_allocations_[subgraph_idx].tensors[tensor_idx];
}

size_t MicroInterpreterGraph::NumSubgraphOutputs(int subgraph_idx) {
  return model_->subgraphs()->Get(subgraph_idx)->outputs() == nullptr
             ? 0
             : model_->subgraphs()->Get(subgraph_idx)->outputs()->size();
}

TfLiteEvalTensor* MicroInterpreterGraph::GetSubgraphOutput(int subgraph_idx,
                                                           int output_idx) {
  int tensor_idx =
      model_->subgraphs()->Get(subgraph_idx)->outputs()->Get(output_idx);
  return &subgraph_allocations_[subgraph_idx].tensors[tensor_idx];
}


#if defined(NMSIS_NN)
extern "C" {

#define TFLM_DSA_DONE       (1u << 2)
#define TFLM_DSA_ERROR_MASK (3u << 3)

__attribute__((section(".text.tflm_hot"), noinline))
uint32_t riscv_nn_prepared_execute_fast(const dsa_prepared_t* p,
                                        const void* input, void* output) {
  const uintptr_t in = reinterpret_cast<uintptr_t>(input);
  const uintptr_t out = reinterpret_cast<uintptr_t>(output);
  if (__builtin_expect(!p || !input || !output, 0)) return DSA_ERR_NULL_PTR;

  const uint32_t ctrl = p->ctrl;
  const uint32_t is_vec = ctrl & NPU_CTRL_VECTOR_ENGINE;
  const uint32_t expected_regs =
      is_vec ? 20u : ((ctrl & NPU_CTRL_HW_CONV) ? 31u : 21u);
  const uint32_t ro_cnt = p->readonly_count;
  if (__builtin_expect(p->valid != DSA_PREPARED_VALID ||
                           p->register_count != expected_regs || ro_cnt > 4u,
                       0)) {
    return DSA_ERR_INVALID_DIM;
  }

  const uint32_t in_bytes = p->input_bytes;
  const uint32_t out_bytes = p->output_bytes;
  const uint32_t in_end = static_cast<uint32_t>(in) + in_bytes;
  const uint32_t out_end = static_cast<uint32_t>(out) + out_bytes;
  if (__builtin_expect(((ctrl & NPU_CTRL_LHS_TILE_PACKED) && (in & 3u)) ||
                           in_end < in_bytes || out_end < out_bytes ||
                           (in < out_end && out < in_end),
                       0)) {
    return DSA_ERR_INVALID_DIM;
  }

  #pragma GCC unroll 1
  for (uint32_t i = 0u; i < ro_cnt; ++i) {
    if (__builtin_expect(
            out < p->readonly[i].end && out_end > p->readonly[i].begin, 0)) {
      return DSA_ERR_INVALID_DIM;
    }
  }

#if defined(__riscv) && !defined(DSA_MMIO_CUSTOM)
  uintptr_t reg_base = DSA_MMIO_BASE;
  __asm__("" : "+r"(reg_base));
#define TFLM_MMIO_WR(off, val)   (*reinterpret_cast<volatile uint32_t*>(reg_base + (off)) = (val))
#define TFLM_MMIO_RD(off)   (*reinterpret_cast<volatile uint32_t*>(reg_base + (off)))
#else
#define TFLM_MMIO_WR(off, val) dsa_reg_write((off), (val))
#define TFLM_MMIO_RD(off)      dsa_reg_read((off))
#endif

  if (__builtin_expect(TFLM_MMIO_RD(NPU_REG_STATUS) & (1u << 1), 0)) {
    return DSA_ERR_BUSY;
  }

  if (p->memory_policy_valid && !is_vec) {
    if (p->ia_bank_count) TFLM_MMIO_WR(NPU_REG_IA_BANKS, p->ia_bank_count);
    TFLM_MMIO_WR(NPU_REG_PS_CONTROL, p->ps_control);
  }

  TFLM_MMIO_WR(NPU_REG_RHS_BASE, p->registers[0].value);
  TFLM_MMIO_WR(NPU_REG_BIAS_BASE, p->registers[1].value);
  if (is_vec) {
    TFLM_MMIO_WR(NPU_REG_Q_MULT, p->registers[2].value);
    TFLM_MMIO_WR(NPU_REG_Q_SHIFT, p->registers[3].value);
    // dsa_prepare_spatial_s8 always encodes LHS_ZP=0 and RHS_ZP=0.
    TFLM_MMIO_WR(NPU_REG_LHS_ZP, 0u);
    TFLM_MMIO_WR(NPU_REG_RHS_ZP, 0u);
    TFLM_MMIO_WR(NPU_REG_DST_ZP, p->registers[6].value);
    TFLM_MMIO_WR(NPU_REG_ACT_MIN, p->registers[7].value);
    TFLM_MMIO_WR(NPU_REG_ACT_MAX, p->registers[8].value);
    TFLM_MMIO_WR(NPU_REG_VECTOR_OP, p->registers[9].value);
    TFLM_MMIO_WR(NPU_REG_VECTOR_LENGTH, p->registers[10].value);
    TFLM_MMIO_WR(NPU_REG_CONV_INPUT_HW, p->registers[11].value);
    TFLM_MMIO_WR(NPU_REG_CONV_CHANNELS, p->registers[12].value);
    // dsa_prepare_spatial_s8 always encodes group_offset=0.
    TFLM_MMIO_WR(NPU_REG_CONV_GROUP_OFFSET, 0u);
    TFLM_MMIO_WR(NPU_REG_CONV_KERNEL_HW, p->registers[14].value);
    TFLM_MMIO_WR(NPU_REG_CONV_OUTPUT_HW, p->registers[15].value);
    TFLM_MMIO_WR(NPU_REG_CONV_STRIDE_HW, p->registers[16].value);
    TFLM_MMIO_WR(NPU_REG_CONV_DILATION_HW, p->registers[17].value);
    TFLM_MMIO_WR(NPU_REG_CONV_PADDING_HW, p->registers[18].value);
    TFLM_MMIO_WR(NPU_REG_CONV_INPUT_OFFSET, p->registers[19].value);
  } else {
    TFLM_MMIO_WR(NPU_REG_K, p->registers[2].value);
    TFLM_MMIO_WR(NPU_REG_N, p->registers[3].value);
    TFLM_MMIO_WR(NPU_REG_M, p->registers[4].value);
    TFLM_MMIO_WR(NPU_REG_LHS_STRIDE_B, p->registers[5].value);
    TFLM_MMIO_WR(NPU_REG_RHS_STRIDE_B, p->registers[6].value);
    TFLM_MMIO_WR(NPU_REG_DST_STRIDE_B, p->registers[7].value);
    TFLM_MMIO_WR(NPU_REG_LHS_ZP, p->registers[8].value);
    TFLM_MMIO_WR(NPU_REG_RHS_ZP, p->registers[9].value);
    TFLM_MMIO_WR(NPU_REG_DST_ZP, p->registers[10].value);
    TFLM_MMIO_WR(NPU_REG_Q_MULT, p->registers[11].value);
    TFLM_MMIO_WR(NPU_REG_Q_SHIFT, p->registers[12].value);
    TFLM_MMIO_WR(NPU_REG_ACT_MIN, p->registers[13].value);
    TFLM_MMIO_WR(NPU_REG_ACT_MAX, p->registers[14].value);
    TFLM_MMIO_WR(NPU_REG_IA_REUSE, p->registers[15].value);
    TFLM_MMIO_WR(NPU_REG_W_REUSE, p->registers[16].value);
    TFLM_MMIO_WR(NPU_REG_ROW_GROUPS, p->registers[17].value);
    TFLM_MMIO_WR(NPU_REG_ROW_TAIL_TILES, p->registers[18].value);
    TFLM_MMIO_WR(NPU_REG_COL_GROUPS, p->registers[19].value);
    TFLM_MMIO_WR(NPU_REG_COL_TAIL_TILES, p->registers[20].value);
    if (__builtin_expect(ctrl & NPU_CTRL_HW_CONV, 0)) {
      // NPU_REG_DATAFLOW (registers[21]) is skipped: REG_CTRL[3] sets
      // cfg_dataflow_mode identically in npu_axil_reg_if.sv.
      TFLM_MMIO_WR(NPU_REG_CONV_INPUT_HW, p->registers[22].value);
      TFLM_MMIO_WR(NPU_REG_CONV_CHANNELS, p->registers[23].value);
      TFLM_MMIO_WR(NPU_REG_CONV_GROUP_OFFSET, p->registers[24].value);
      TFLM_MMIO_WR(NPU_REG_CONV_KERNEL_HW, p->registers[25].value);
      TFLM_MMIO_WR(NPU_REG_CONV_OUTPUT_HW, p->registers[26].value);
      TFLM_MMIO_WR(NPU_REG_CONV_STRIDE_HW, p->registers[27].value);
      TFLM_MMIO_WR(NPU_REG_CONV_DILATION_HW, p->registers[28].value);
      TFLM_MMIO_WR(NPU_REG_CONV_PADDING_HW, p->registers[29].value);
      TFLM_MMIO_WR(NPU_REG_CONV_INPUT_OFFSET, p->registers[30].value);
    }
  }

  TFLM_MMIO_WR(NPU_REG_LHS_BASE, static_cast<uint32_t>(in));
  TFLM_MMIO_WR(NPU_REG_DST_BASE, static_cast<uint32_t>(out));
  if (p->spatial) TFLM_MMIO_WR(NPU_REG_CONV_INPUT_BASE, static_cast<uint32_t>(in));
  // Pre-start NPU_REG_STATUS W1C is skipped: REG_CTRL[0] clears done_sticky
  // atomically in npu_axil_reg_if.sv.
  __asm__ volatile("" ::: "memory");
  TFLM_MMIO_WR(NPU_REG_CTRL, ctrl);

  uint32_t status;
  uint32_t timeout = 100000000u;
  do {
    status = TFLM_MMIO_RD(NPU_REG_STATUS);
    if (status & TFLM_DSA_DONE) break;
  } while (--timeout != 0u);
  if (__builtin_expect(!timeout, 0)) return DSA_ERR_TIMEOUT;

  __asm__ volatile("" ::: "memory");
  // On no-error completion, last_done_data_q == last_err_code == 0 in
  // npu_axil_reg_if.sv, so skip redundant NPU_REG_WB_DATA MMIO read.
  const uint32_t result = (status & TFLM_DSA_ERROR_MASK) >> 3;
  TFLM_MMIO_WR(NPU_REG_STATUS, TFLM_DSA_DONE);
  __asm__ volatile("" ::: "memory");
  return result;

#undef TFLM_MMIO_WR
#undef TFLM_MMIO_RD
}

}  // extern "C"

namespace nmsis_nn {

__attribute__((section(".text.tflm_hot"), noinline))
TfLiteStatus InvokePreparedCommon(
    TfLiteContext* context, TfLiteNode* node, const dsa_prepared_t* prepared,
    const PreparedTensorBindings* tensors, uint32_t accelerator,
    TfLiteStatus (*fallback)(TfLiteContext*, TfLiteNode*)) {
  if (__builtin_expect(prepared && prepared->valid == DSA_PREPARED_VALID &&
                           dsa_nn_accelerator_enabled(accelerator),
                       1)) {
    if (__builtin_expect(
            tensors->types_int8 &&
                (!tensors->filter ||
                 PreparedWeightsMatch(prepared, tensors->filter,
                                      tensors->bias)),
            1)) {
      const uint32_t status = riscv_nn_prepared_execute_fast(
          prepared, tensors->input->data.raw_const, tensors->output->data.raw);
      return __builtin_expect(status == DSA_SUCCESS, 1) ? kTfLiteOk
                                                        : kTfLiteError;
    }
  }
  return fallback(context, node);
}

}  // namespace nmsis_nn
#endif  // defined(NMSIS_NN)

}  // namespace tflite
