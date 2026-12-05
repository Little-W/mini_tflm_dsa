/* SPDX-License-Identifier: Apache-2.0 */
#ifndef TFLITE_MICRO_NMSIS_NN_S16_DISPATCH_H_
#define TFLITE_MICRO_NMSIS_NN_S16_DISPATCH_H_

#include "tensorflow/lite/micro/kernels/nmsis_nn/prepared.h"

namespace tflite {
namespace nmsis_nn {

// Returns 0 for software fallback, 1 for completed hardware, and -1 for a
// started operation that must not be repeated in software.
inline int TrySpatialS16(uint32_t operation, const nmsis_nn_dims& in,
                         const nmsis_nn_dims& filter, const nmsis_nn_dims& out,
                         int stride_h, int stride_w, int dilation_h, int dilation_w,
                         int pad_h, int pad_w, int activation_min, int activation_max,
                         const int16_t* input, const int8_t* weights, const int64_t* bias,
                         const int32_t* multipliers, const int32_t* shifts, int16_t* output) {
#if DSA_NN_VECTOR_ENABLE
  if (in.n != 1 || out.n != 1 || in.h <= 0 || in.w <= 0 || in.c <= 0 ||
      out.h <= 0 || out.w <= 0 || out.c != in.c || filter.h <= 0 || filter.w <= 0 ||
      stride_h <= 0 || stride_w <= 0 || dilation_h <= 0 || dilation_w <= 0 ||
      pad_h < 0 || pad_w < 0 ||
      !dsa_nn_accelerator_enabled(operation == DSA_VECTOR_OP_DW_S8 ? DSA_NN_ACCEL_DW : DSA_NN_ACCEL_POOL)) return 0;
  if ((operation == DSA_VECTOR_OP_AVGPOOL_S8 || operation == DSA_VECTOR_OP_MAXPOOL_S8) &&
      out.h == 1 && out.w == 1 && filter.h == in.h && filter.w == in.w &&
      pad_h == 0 && pad_w == 0 && dilation_h == 1 && dilation_w == 1) return 0;
  dsa_vector_config_t c = {};
  c.operation=operation; c.vector_s16=1;
  c.input_h=in.h; c.input_w=in.w; c.input_c=in.c;
  c.output_h=out.h; c.output_w=out.w; c.kernel_h=filter.h; c.kernel_w=filter.w;
  c.stride_h=stride_h; c.stride_w=stride_w; c.dilation_h=dilation_h; c.dilation_w=dilation_w;
  c.pad_top=pad_h; c.pad_left=pad_w; c.activation_min=activation_min; c.activation_max=activation_max;
  dsa_vector_s16_buffers_t buffers = {input, weights, bias, multipliers, shifts, output};
  int started=0;
  const uint32_t status=dsa_vector_s16_try(&c, &buffers, &started);
  if (status==DSA_SUCCESS) return 1;
  return started ? -1 : 0;
#else
  (void)operation; (void)in; (void)filter; (void)out; (void)stride_h; (void)stride_w;
  (void)dilation_h; (void)dilation_w; (void)pad_h; (void)pad_w; (void)activation_min;
  (void)activation_max; (void)input; (void)weights; (void)bias; (void)multipliers;
  (void)shifts; (void)output;
  return 0;
#endif
}
}  // namespace nmsis_nn
}  // namespace tflite
#endif
