#include <cstdint>
#include <cstdio>
#include <random>
#include <vector>

#include "tensorflow/lite/kernels/internal/reference/integer_ops/pooling.h"

int main() {
  std::mt19937 rng(3471);
  for (int test = 0; test < 1200; ++test) {
    const int count = test == 0 ? 0 : (test == 1 ? 65535 : 1 + int(rng() % 256));
    const int32_t input_dims[] = {1, 1, count, 1};
    const int32_t output_dims[] = {1, 1, 1, 1};
    tflite::RuntimeShape input_shape(4, input_dims), output_shape(4, output_dims);
    tflite::PoolParams params{};
    params.filter_height = 1;
    params.filter_width = count ? count : 1;
    params.stride_height = 1;
    params.stride_width = 1;
    params.quantized_activation_min = -20000;
    params.quantized_activation_max = 19000;
    std::vector<int16_t> values(count ? count : 1);
    int32_t sum = 0;
    for (int i = 0; i < count; ++i) {
      values[i] = test == 1 ? int16_t(-32768) : int16_t(rng());
      sum += values[i];
    }
    int16_t result = 0;
    const bool ok = tflite::reference_integer_ops::AveragePool(
        params, input_shape, values.data(), output_shape, &result);
    std::printf("%d %d %d %d %d %d\n", sum, count,
                params.quantized_activation_min, params.quantized_activation_max,
                int(result), int(!ok));
  }
}
