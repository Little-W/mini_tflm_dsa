/* SPDX-License-Identifier: Apache-2.0 */
#include <algorithm>
#include <cmath>
#include <cstdint>
#include "tensorflow/lite/kernels/internal/quantization_util.h"

extern "C" int model_softmax_parameters(double beta, double scale,
                                        int32_t* multiplier, int* shift,
                                        int* diff_min) {
  if (!multiplier || !shift || !diff_min || !std::isfinite(beta) ||
      !std::isfinite(scale) || beta <= 0 || scale <= 0) return 1;
  const double real = std::min(beta * scale * (1LL << 26),
                               static_cast<double>((1LL << 31) - 1));
  if (!(real > 1)) return 2;
  tflite::PreprocessSoftmaxScaling(beta, scale, 5, multiplier, shift);
  if (*multiplier <= 0 || *shift < 0 || *shift > 31) return 3;
  *diff_min = -tflite::CalculateInputRadius(5, *shift);
  return 0;
}
