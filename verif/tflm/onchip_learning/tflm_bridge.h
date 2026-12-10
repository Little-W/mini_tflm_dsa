/* SPDX-License-Identifier: Apache-2.0 */
#ifndef TFLM_ONCHIP_LEARNING_BRIDGE_H_
#define TFLM_ONCHIP_LEARNING_BRIDGE_H_

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int tflm_learning_reset(uint32_t model_address);
int tflm_learning_reset_ex(uint32_t backbone_address, uint32_t head_address,
                           uint32_t input_bytes, uint32_t feature_bytes,
                           uint32_t class_count);
int tflm_learning_reset_head(uint32_t head_address);
int tflm_learning_extract_features(const int8_t* raw_input, int8_t* features);
int tflm_learning_invoke(const int8_t* features, int8_t* probabilities);
int tflm_learning_invoke_batch(const int8_t* features, uint32_t num_rows,
                               int8_t* probabilities);
int tflm_learning_invoke_batch_logits(const int8_t* features, uint32_t num_rows,
                                      int8_t* logits);
int8_t* tflm_learning_weights(uint32_t* weight_bytes);

#ifdef __cplusplus
}
#endif

#endif
