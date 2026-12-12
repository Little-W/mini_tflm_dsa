/* SPDX-License-Identifier: Apache-2.0 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "dsa_accel.h"
#include "dsa_vector.h"
#include "riscv_nn_dsa.h"
#include "tflm_bridge.h"

#define OCL_MAGIC 0x314c434fu
#define OCL_VERSION 1u
#define OCL_DEFAULT_DATA_ADDRESS 0x00180000u
#define OCL_CONFIG_ADDRESS 0x001e0000u
#define OCL_MAX_INPUT_BYTES 3072u
#define OCL_MAX_FEATURE_BYTES 64u
#define OCL_MAX_CLASSES 10u
#define OCL_MAX_WEIGHT_BYTES (OCL_MAX_FEATURE_BYTES * OCL_MAX_CLASSES)
#define OCL_NPU_TILE 16u
#define OCL_MAX_STEPS 128u
#define OCL_MAX_BATCH 24u
#define OCL_MAX_CACHED_SAMPLES 360u
#define OCL_NETWORK_BEGIN 0xc0f10001u
#define OCL_NETWORK_END 0xc0f10002u

typedef struct {
  uint32_t magic;
  uint32_t version;
  uint32_t case_id;
  uint32_t train_count;
  uint32_t eval_count;
  uint32_t steps;
  uint32_t batch_size;
  uint32_t weight_bytes;
  uint32_t neg_lr_q8;
  uint32_t seed_base;
  uint32_t reserved[6];
} ocl_config_t;

typedef struct {
  uint32_t magic;
  uint32_t version;
  uint32_t complete;
  uint32_t error;
  uint32_t case_id;
  uint32_t train_count;
  uint32_t eval_count;
  uint32_t steps;
  uint32_t weight_bytes;
  uint32_t before_loss_q8;
  uint32_t after_loss_q8;
  uint32_t before_accuracy_q8;
  uint32_t after_accuracy_q8;
  uint32_t cycles;
  uint32_t changed_weight_count;
  uint32_t update_commands;
} ocl_result_t;

volatile ocl_result_t ocl_result;
static int16_t moment[OCL_MAX_WEIGHT_BYTES] __attribute__((aligned(64)));
static int8_t weights_tiled[OCL_MAX_WEIGHT_BYTES] __attribute__((aligned(64)));
static int8_t initial_weights[OCL_MAX_WEIGHT_BYTES];
static int8_t cached_features[OCL_MAX_CACHED_SAMPLES][OCL_MAX_FEATURE_BYTES]
    __attribute__((aligned(16)));
static uint8_t cached_labels[OCL_MAX_CACHED_SAMPLES];
static int8_t batch_features[OCL_MAX_BATCH][OCL_MAX_FEATURE_BYTES]
    __attribute__((aligned(16)));
static int8_t batch_probabilities[OCL_MAX_BATCH * OCL_MAX_CLASSES]
    __attribute__((aligned(16)));
static uint8_t batch_labels[OCL_MAX_BATCH];
static int features_cached;
static int network_started;
static uint32_t active_data_address = OCL_DEFAULT_DATA_ADDRESS;

extern uint32_t soc_get_cycle(void);

static volatile const ocl_config_t* Config(void) {
  return (volatile const ocl_config_t*)OCL_CONFIG_ADDRESS;
}

static const uint8_t* SampleRecord(uint32_t index, uint32_t record_bytes) {
  return (const uint8_t*)(uintptr_t)active_data_address +
         (size_t)index * (size_t)record_bytes;
}

static void Marker(uint32_t value) {
  __asm__ volatile("" ::: "memory");
  *(volatile uint32_t*)0x2000000cu = value;
  __asm__ volatile("" ::: "memory");
}

static int Fail(uint32_t error) {
  ocl_result.error = error;
  ocl_result.complete = 1;
  printf("OCL_ERROR code=%u\n", error);
  if (network_started) Marker(OCL_NETWORK_END);
  return (int)(0x99010000u | error);
}

static void SetSeed(uint32_t seed) {
  dsa_reg_write(NPU_REG_ZO_SEED, seed);
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL | NPU_ZO_SEED_LOAD);
}

static int WaitNpu(void) {
  uint32_t status = 0;
  for (uint32_t cycle = 0; cycle < 20000000u; ++cycle) {
    status = dsa_reg_read(NPU_REG_STATUS);
    if (status & NPU_STATUS_DONE) {
      const uint32_t error = status & NPU_STATUS_ERR_MASK;
      dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
      return error ? -1 : 0;
    }
  }
  return -2;
}

static int RunVector(void) {
  dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
  dsa_reg_write(NPU_REG_CTRL, NPU_CTRL_VECTOR_ENGINE | DSA_CTRL_START);
  return WaitNpu();
}

static inline uint32_t SampleLoss(const int8_t* probabilities, uint8_t label) {
  const int32_t probability = (int32_t)probabilities[label] + 128;
  return 255u - (uint32_t)probability;
}

static inline void CopyWords16(void* dst, const void* src) {
  uint32_t* d = (uint32_t*)dst;
  const uint32_t* s = (const uint32_t*)src;
  d[0] = s[0];
  d[1] = s[1];
  d[2] = s[2];
  d[3] = s[3];
}

static inline void CopyFeatureRow(int8_t* dst, const int8_t* src,
                                  uint32_t feature_bytes) {
  uint32_t* d = (uint32_t*)dst;
  const uint32_t* s = (const uint32_t*)src;
  const uint32_t words = feature_bytes >> 2;
  for (uint32_t w = 0; w < words; ++w) d[w] = s[w];
}

static int CacheAllFeatures(uint32_t total_count, uint32_t input_bytes) {
  const uint32_t record_bytes = input_bytes + 1u;
  if (total_count > OCL_MAX_CACHED_SAMPLES) {
    features_cached = 0;
    return 0;
  }
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
  for (uint32_t i = 0; i < total_count; ++i) {
    const uint8_t* rec = SampleRecord(i, record_bytes);
    if (tflm_learning_extract_features((const int8_t*)rec, cached_features[i])) {
      return -1;
    }
    cached_labels[i] = rec[input_bytes];
  }
  features_cached = 1;
  return 0;
}

static int EvaluateCached(uint32_t start_index, uint32_t count,
                          uint32_t input_bytes, uint32_t feature_bytes,
                          uint32_t class_count, uint32_t* loss_q8,
                          uint32_t* accuracy_q8) {
  uint64_t total_loss = 0;
  uint32_t correct = 0;
  const uint32_t record_bytes = input_bytes + 1u;
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);

  if (features_cached) {
    uint32_t offset = 0u;
    while (offset < count) {
      const uint32_t chunk = (count - offset > OCL_NPU_TILE)
                                 ? OCL_NPU_TILE
                                 : (count - offset);
      if (tflm_learning_invoke_batch(&cached_features[start_index + offset][0],
                                     chunk, batch_probabilities)) {
        return -1;
      }
      for (uint32_t i = 0; i < chunk; ++i) {
        const int8_t* probs = &batch_probabilities[i * class_count];
        const uint8_t label = cached_labels[start_index + offset + i];
        uint32_t best = 0;
        for (uint32_t c = 1; c < class_count; ++c) {
          if (probs[c] > probs[best]) best = c;
        }
        total_loss += SampleLoss(probs, label);
        correct += (best == label);
      }
      offset += chunk;
    }
  } else {
    int8_t features[OCL_MAX_FEATURE_BYTES] __attribute__((aligned(16)));
    int8_t probabilities[OCL_MAX_CLASSES];
    (void)feature_bytes;
    for (uint32_t i = 0; i < count; ++i) {
      const uint8_t* rec = SampleRecord(start_index + i, record_bytes);
      const uint8_t label = rec[input_bytes];
      if (tflm_learning_extract_features((const int8_t*)rec, features)) return -1;
      if (tflm_learning_invoke(features, probabilities)) return -1;
      uint32_t best = 0;
      for (uint32_t c = 1; c < class_count; ++c) {
        if (probabilities[c] > probabilities[best]) best = c;
      }
      total_loss += SampleLoss(probabilities, label);
      correct += (best == label);
    }
  }
  *loss_q8 = (uint32_t)(total_loss / count);
  *accuracy_q8 = (uint32_t)(((uint64_t)correct * 256u) / count);
  return 0;
}

static const uint16_t kSbl64Lut[256] = {
    136u, 135u, 134u, 133u, 133u, 132u, 131u, 130u, 129u, 128u, 127u, 127u, 126u, 125u, 124u, 123u,
    122u, 121u, 121u, 120u, 119u, 118u, 117u, 116u, 116u, 115u, 114u, 113u, 112u, 111u, 111u, 110u,
    109u, 108u, 107u, 106u, 106u, 105u, 104u, 103u, 102u, 102u, 101u, 100u,  99u,  98u,  98u,  97u,
     96u,  95u,  95u,  94u,  93u,  92u,  92u,  91u,  90u,  89u,  88u,  88u,  87u,  86u,  86u,  85u,
     84u,  83u,  83u,  82u,  81u,  80u,  80u,  79u,  78u,  78u,  77u,  76u,  76u,  75u,  74u,  73u,
     73u,  72u,  71u,  71u,  70u,  69u,  69u,  68u,  67u,  67u,  66u,  65u,  65u,  64u,  64u,  63u,
     62u,  62u,  61u,  60u,  60u,  59u,  59u,  58u,  57u,  57u,  56u,  56u,  55u,  55u,  54u,  53u,
     53u,  52u,  52u,  51u,  51u,  50u,  50u,  49u,  48u,  48u,  47u,  47u,  46u,  46u,  45u,  45u,
     44u,  44u,  43u,  43u,  42u,  42u,  41u,  41u,  40u,  40u,  40u,  39u,  39u,  38u,  38u,  37u,
     37u,  36u,  36u,  36u,  35u,  35u,  34u,  34u,  33u,  33u,  33u,  32u,  32u,  31u,  31u,  31u,
     30u,  30u,  30u,  29u,  29u,  28u,  28u,  28u,  27u,  27u,  27u,  26u,  26u,  26u,  25u,  25u,
     25u,  24u,  24u,  24u,  24u,  23u,  23u,  23u,  22u,  22u,  22u,  21u,  21u,  21u,  21u,  20u,
     20u,  20u,  20u,  19u,  19u,  19u,  18u,  18u,  18u,  18u,  18u,  17u,  17u,  17u,  17u,  16u,
     16u,  16u,  16u,  15u,  15u,  15u,  15u,  15u,  14u,  14u,  14u,  14u,  14u,  13u,  13u,  13u,
     13u,  13u,  13u,  12u,  12u,  12u,  12u,  12u,  12u,  11u,  11u,  11u,  11u,  11u,  11u,  10u,
     10u,  10u,  10u,  10u,  10u,  10u,   9u,   9u,   9u,   9u,   9u,   9u,   9u,   8u,   8u,   8u,
};

#ifndef OCL_USE_ORCA_V2_LEGACY
/* Set to 1 to run legacy ORCA-QZO v2.0 (REG_ZO_CTRL[22] == 0, RWH-H64 + IOMB). */
#define OCL_USE_ORCA_V2_LEGACY 0
#endif

static uint32_t LfsrInitSw(uint32_t seed) {
  return (seed == 0u) ? 0x2468ACE1u : seed;
}

static uint32_t LfsrStepSw(uint32_t state) {
  uint32_t cur = LfsrInitSw(state);
  return (cur >> 1) ^ ((cur & 1u) ? 0x80200003u : 0u);
}

static int EvaluateCleanOrca(const ocl_config_t* config, uint32_t class_count,
                             uint32_t* class_loss_out) {
  uint32_t offset = 0u;
  for (uint32_t c = 0; c < class_count; ++c) class_loss_out[c] = 0u;
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
  while (offset < config->batch_size) {
    const uint32_t chunk = (config->batch_size - offset > OCL_NPU_TILE)
                               ? OCL_NPU_TILE
                               : (config->batch_size - offset);
    if (tflm_learning_invoke_batch_logits(batch_features[offset], chunk,
                                          batch_probabilities)) {
      return -1;
    }
    for (uint32_t i = 0; i < chunk; ++i) {
      const uint8_t y = batch_labels[offset + i];
      const int8_t* logits = &batch_probabilities[i * class_count];
      for (uint32_t c = 0; c < class_count; ++c) {
        int32_t lv = (int32_t)logits[c];
        int32_t idx = ((c == y) ? lv : -lv) + 128;
        if (idx < 0) idx = 0;
        if (idx > 255) idx = 255;
        class_loss_out[c] +=
            ((c == y) ? (class_count - 1u) : 1u) * (uint32_t)kSbl64Lut[idx];
      }
    }
    offset += chunk;
  }
  return 0;
}

static int EvaluateCoordOrca(const ocl_config_t* config, uint32_t seed,
                             uint32_t coord_idx, uint32_t class_count,
                             uint32_t mu_sel, uint32_t* class_loss_out) {
  uint32_t offset = 0u;
  const uint32_t ctrl =
      dsa_zo_build_coord_ctrl(coord_idx, class_count, mu_sel, 0u);
  for (uint32_t c = 0; c < class_count; ++c) class_loss_out[c] = 0u;
  while (offset < config->batch_size) {
    const uint32_t chunk = (config->batch_size - offset > OCL_NPU_TILE)
                               ? OCL_NPU_TILE
                               : (config->batch_size - offset);
    SetSeed(seed);
    dsa_reg_write(NPU_REG_ZO_CTRL, ctrl);
    if (tflm_learning_invoke_batch_logits(batch_features[offset], chunk,
                                          batch_probabilities)) {
      dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
      return -1;
    }
    for (uint32_t i = 0; i < chunk; ++i) {
      const uint8_t y = batch_labels[offset + i];
      const int8_t* logits = &batch_probabilities[i * class_count];
      for (uint32_t c = 0; c < class_count; ++c) {
        int32_t lv = (int32_t)logits[c];
        int32_t idx = ((c == y) ? lv : -lv) + 128;
        if (idx < 0) idx = 0;
        if (idx > 255) idx = 255;
        class_loss_out[c] +=
            ((c == y) ? (class_count - 1u) : 1u) * (uint32_t)kSbl64Lut[idx];
      }
    }
    offset += chunk;
  }
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
  return 0;
}

static int EvaluateDirectionOrca(const ocl_config_t* config, uint32_t frame_seed,
                                 uint32_t h_idx, uint32_t class_count,
                                 uint32_t* class_loss_out) {
  uint32_t offset = 0u;
  for (uint32_t c = 0; c < class_count; ++c) class_loss_out[c] = 0u;
  const uint32_t ctrl = NPU_ZO_PERTURB_ENABLE | NPU_ZO_RWH_ENABLE |
                        NPU_ZO_NUM_CLASSES(class_count) | NPU_ZO_H_IDX(h_idx);
  while (offset < config->batch_size) {
    const uint32_t chunk = (config->batch_size - offset > OCL_NPU_TILE)
                               ? OCL_NPU_TILE
                               : (config->batch_size - offset);
    SetSeed(frame_seed);
    dsa_reg_write(NPU_REG_ZO_CTRL, ctrl);
    if (tflm_learning_invoke_batch_logits(batch_features[offset], chunk,
                                          batch_probabilities)) {
      dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
      return -1;
    }
    for (uint32_t i = 0; i < chunk; ++i) {
      const uint8_t y = batch_labels[offset + i];
      const int8_t* logits = &batch_probabilities[i * class_count];
      for (uint32_t c = 0; c < class_count; ++c) {
        int32_t lv = (int32_t)logits[c];
        if (c == y) {
          int32_t idx = lv + 128;
          if (idx < 0) idx = 0;
          if (idx > 255) idx = 255;
          class_loss_out[c] += (class_count - 1u) * (uint32_t)kSbl64Lut[idx];
        } else {
          int32_t idx = -lv + 128;
          if (idx < 0) idx = 0;
          if (idx > 255) idx = 255;
          class_loss_out[c] += (uint32_t)kSbl64Lut[idx];
        }
      }
    }
    offset += chunk;
  }
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
  return 0;
}

static int UpdateMomentOrca(uint32_t frame_seed, uint32_t h_idx,
                            uint32_t target_cls, uint32_t class_count,
                            int nodecay, int8_t difference,
                            uint32_t weight_bytes, uint32_t* clz_k) {
  SetSeed(frame_seed);
  dsa_reg_write(NPU_REG_ZO_SCALAR, (uint32_t)(uint8_t)difference);
  dsa_reg_write(NPU_REG_LHS_BASE, (uint32_t)(uintptr_t)moment);
  dsa_reg_write(NPU_REG_DST_BASE, (uint32_t)(uintptr_t)moment);
  dsa_reg_write(NPU_REG_VECTOR_OP, DSA_VECTOR_OP_ADD_S8);
  dsa_reg_write(NPU_REG_VECTOR_LENGTH, weight_bytes);
  const uint32_t ctrl = NPU_ZO_MODE_EMA | NPU_ZO_RWH_ENABLE | NPU_ZO_CLS_ENABLE |
                        NPU_ZO_TARGET_CLS(target_cls) |
                        NPU_ZO_NUM_CLASSES(class_count) |
                        NPU_ZO_H_IDX(h_idx) |
                        (nodecay ? NPU_ZO_EMA_NODECAY : 0u);
  dsa_reg_write(NPU_REG_ZO_CTRL, ctrl);
  if (RunVector()) return -1;
  *clz_k = dsa_reg_read(NPU_REG_ZO_CLZ_STAT) & 0x1fu;
  return 0;
}

static int UpdateWeightsOrca(int8_t* dst_weights, uint32_t weight_bytes,
                             uint32_t target_cls, uint32_t class_count,
                             int16_t neg_lr_q8) {
  dsa_reg_write(NPU_REG_LHS_BASE, (uint32_t)(uintptr_t)moment);
  dsa_reg_write(NPU_REG_RHS_BASE, (uint32_t)(uintptr_t)dst_weights);
  dsa_reg_write(NPU_REG_DST_BASE, (uint32_t)(uintptr_t)dst_weights);
  dsa_reg_write(NPU_REG_VECTOR_OP, DSA_VECTOR_OP_ADD_S8);
  dsa_reg_write(NPU_REG_VECTOR_LENGTH, weight_bytes);
  dsa_reg_write(NPU_REG_ACT_MIN, (uint32_t)-127);
  dsa_reg_write(NPU_REG_ACT_MAX, 127u);
  dsa_reg_write(NPU_REG_ZO_SCALAR, (uint32_t)(uint16_t)neg_lr_q8 << 8);
  const uint32_t ctrl = NPU_ZO_MODE_UPDATE | NPU_ZO_SR_ENABLE | NPU_ZO_CLS_ENABLE |
                        NPU_ZO_TARGET_CLS(target_cls) |
                        NPU_ZO_NUM_CLASSES(class_count);
  dsa_reg_write(NPU_REG_ZO_CTRL, ctrl);
  return RunVector();
}

static int PrepareStepBatch(const ocl_config_t* config, uint32_t step,
                            uint32_t input_bytes, uint32_t feature_bytes,
                            uint32_t class_count) {
  const uint32_t record_bytes = input_bytes + 1u;
  const uint32_t samples_per_class = config->train_count / class_count;
  const uint32_t mult = config->batch_size / class_count;
  uint32_t slot = 0;
  if (!features_cached) dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
  for (uint32_t m = 0; m < mult; ++m) {
    for (uint32_t class_id = 0; class_id < class_count; ++class_id) {
      const uint32_t sample_index =
          class_id * samples_per_class + ((step * mult + m) % samples_per_class);
      if (features_cached) {
        CopyFeatureRow(batch_features[slot], cached_features[sample_index],
                       feature_bytes);
        batch_labels[slot] = cached_labels[sample_index];
      } else {
        const uint8_t* rec = SampleRecord(sample_index, record_bytes);
        if (tflm_learning_extract_features((const int8_t*)rec,
                                           batch_features[slot])) {
          return -1;
        }
        batch_labels[slot] = rec[input_bytes];
      }
      ++slot;
    }
  }
  return 0;
}

static void PackWeightsTiled(const int8_t* src, int8_t* dst,
                             uint32_t feature_bytes, uint32_t class_count) {
  const uint32_t n_tiles = feature_bytes / OCL_NPU_TILE;
  for (uint32_t t = 0; t < n_tiles; ++t) {
    for (uint32_t m = 0; m < class_count; ++m) {
      const uint32_t chunk_idx = t * class_count + m;
      CopyWords16(&dst[chunk_idx * OCL_NPU_TILE],
                  &src[m * feature_bytes + t * OCL_NPU_TILE]);
    }
  }
}

static void UnpackWeightsTiled(const int8_t* src, int8_t* dst,
                               uint32_t feature_bytes, uint32_t class_count) {
  const uint32_t n_tiles = feature_bytes / OCL_NPU_TILE;
  for (uint32_t t = 0; t < n_tiles; ++t) {
    for (uint32_t m = 0; m < class_count; ++m) {
      const uint32_t chunk_idx = t * class_count + m;
      CopyWords16(&dst[m * feature_bytes + t * OCL_NPU_TILE],
                  &src[chunk_idx * OCL_NPU_TILE]);
    }
  }
}

int main(void) {
  const volatile ocl_config_t* cfg = Config();
  const ocl_config_t config = *(const volatile ocl_config_t*)cfg;
  const uint32_t model_address = config.reserved[0];
  const uint32_t backbone_address = config.reserved[1];
  const uint32_t input_bytes = config.reserved[2] ? config.reserved[2] : 64u;
  const uint32_t feature_bytes =
      config.reserved[3] ? config.reserved[3] : input_bytes;
  const uint32_t class_count = config.reserved[4] ? config.reserved[4] : 10u;
  active_data_address = config.reserved[5] ? config.reserved[5] : OCL_DEFAULT_DATA_ADDRESS;
  const uint32_t record_bytes = input_bytes + 1u;
  uint32_t weight_bytes = 0;
  int8_t* weights = 0;
  uint32_t before_loss = 0, before_accuracy = 0;
  uint32_t after_loss = 0, after_accuracy = 0;
  const uint32_t start_cycle = soc_get_cycle();

  memset((void*)&ocl_result, 0, sizeof(ocl_result));
  ocl_result.magic = OCL_MAGIC;
  ocl_result.version = OCL_VERSION;
  ocl_result.case_id = config.case_id;
  ocl_result.train_count = config.train_count;
  ocl_result.eval_count = config.eval_count;
  ocl_result.steps = config.steps;
  ocl_result.weight_bytes = config.weight_bytes;
  if (config.magic != OCL_MAGIC || config.version != OCL_VERSION ||
      config.case_id < 1u || config.case_id > 6u ||
      input_bytes == 0u || input_bytes > OCL_MAX_INPUT_BYTES ||
      feature_bytes == 0u || feature_bytes > OCL_MAX_FEATURE_BYTES ||
      (feature_bytes & (OCL_NPU_TILE - 1u)) ||
      class_count < 2u || class_count > OCL_MAX_CLASSES ||
      config.train_count < class_count ||
      config.train_count % class_count || config.eval_count == 0u ||
      config.steps == 0u || config.steps > OCL_MAX_STEPS ||
      (config.batch_size == 0u || config.batch_size > OCL_MAX_BATCH ||
       config.batch_size % class_count) ||
      config.weight_bytes != feature_bytes * class_count ||
      config.weight_bytes > OCL_MAX_WEIGHT_BYTES ||
      (config.weight_bytes & 63u)) {
    return Fail(1);
  }
  for (uint32_t i = 0; i < config.train_count; ++i) {
    if (SampleRecord(i, record_bytes)[input_bytes] >= class_count) return Fail(2);
  }
  for (uint32_t i = 0; i < config.eval_count; ++i) {
    if (SampleRecord(config.train_count + i, record_bytes)[input_bytes] >=
        class_count) {
      return Fail(3);
    }
  }

  Marker(OCL_NETWORK_BEGIN);
  network_started = 1;
  dsa_nn_set_accelerators(DSA_NN_ACCEL_ALL);
  if (model_address < 0x00100000u || model_address >= active_data_address ||
      (model_address & 3u)) {
    return Fail(4);
  }
  if (backbone_address != 0u &&
      (backbone_address < 0x00100000u || backbone_address >= active_data_address ||
       (backbone_address & 3u))) {
    return Fail(4);
  }
  if (tflm_learning_reset_ex(backbone_address, model_address, input_bytes,
                             feature_bytes, class_count)) {
    return Fail(5);
  }
  weights = tflm_learning_weights(&weight_bytes);
  if (!weights || weight_bytes != config.weight_bytes) return Fail(6);

  memcpy(initial_weights, weights, weight_bytes);
  memset(moment, 0, sizeof(moment));
  PackWeightsTiled(weights, weights_tiled, feature_bytes, class_count);
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);

  if (CacheAllFeatures(config.train_count + config.eval_count, input_bytes)) {
    return Fail(7);
  }

  if (EvaluateCached(config.train_count, config.eval_count, input_bytes,
                     feature_bytes, class_count, &before_loss,
                     &before_accuracy)) {
    return Fail(7);
  }

  printf("OCL_CASE id=%u train=%u eval=%u steps=%u in=%u feat=%u cls=%u bb=0x%08x\n",
         config.case_id, config.train_count, config.eval_count, config.steps,
         input_bytes, feature_bytes, class_count, backbone_address);

#if !OCL_USE_ORCA_V2_LEGACY
  /* ORCA-QZO v3.2 (SC-BCGE+): Pure-integer single-coordinate perturbation
   * (REG_ZO_CTRL[22]=1, mu=4 -> mu=2 two-phase schedule, [-127, 127] reflection).
   * Compile with -DOCL_USE_ORCA_V2_LEGACY=1 for bit-exact v2.0 RWH-H64 mode. */
  {
    const uint32_t total_steps = (config.steps > 0u) ? config.steps : 1u;
    const uint32_t phase_split = total_steps / 2u;
    const uint32_t coords_per_step = 4u;
    uint32_t coord_seed = LfsrInitSw(config.seed_base);
    uint32_t coord_cursor = 0u;

    for (uint32_t step = 0; step < total_steps; ++step) {
      uint32_t base_losses[OCL_MAX_CLASSES];
      const uint32_t mu_sel = (step >= phase_split) ? 1u : 0u;
      const int32_t mu = mu_sel ? 2 : 4;
      const int32_t lr_shift = mu_sel ? 4 : 3;

      if (PrepareStepBatch(&config, step, input_bytes, feature_bytes,
                           class_count)) {
        return Fail(8);
      }
      if (EvaluateCleanOrca(&config, class_count, base_losses)) {
        return Fail(8);
      }

      for (uint32_t q = 0; q < coords_per_step; ++q) {
        uint32_t pert_losses[OCL_MAX_CLASSES];
        const uint32_t coord_idx = coord_cursor % feature_bytes;
        const uint32_t tile_idx = coord_idx >> 4;
        const uint32_t lane_idx = coord_idx & 15u;
        uint32_t lfsr_s = LfsrInitSw(coord_seed);

        ++coord_cursor;
        if (EvaluateCoordOrca(&config, coord_seed, coord_idx, class_count,
                              mu_sel, pert_losses)) {
          return Fail(8);
        }

        /* Advance SW LFSR to match hardware kernel_loader row/tile schedule. */
        for (uint32_t t = 0; t < tile_idx * class_count; ++t) {
          lfsr_s = LfsrStepSw(lfsr_s);
        }
        for (uint32_t c = 0; c < class_count; ++c) {
          const uint32_t w_idx = c * feature_bytes + coord_idx;
          const int32_t w_cur = (int32_t)weights[w_idx];
          const int32_t z_sign = ((lfsr_s >> lane_idx) & 1u) ? 1 : -1;
          const int32_t eff_sign = dsa_zo_reflect_sign(w_cur, z_sign, mu);
          const int32_t delta_l =
              (int32_t)pert_losses[c] - (int32_t)base_losses[c];
          const int32_t g_est = eff_sign * delta_l;
          /* Pure-integer momentum EMA (7/8 decay) + reflected coordinate step. */
          int32_t m_acc = (int32_t)moment[w_idx];
          m_acc = m_acc - (m_acc >> 3) + (g_est >> lr_shift);
          if (m_acc > 32767) m_acc = 32767;
          if (m_acc < -32767) m_acc = -32767;
          moment[w_idx] = (int16_t)m_acc;

          int32_t step_dw = (m_acc >= 0) ? ((m_acc + (1 << (lr_shift - 1))) >> lr_shift)
                                         : -((-m_acc + (1 << (lr_shift - 1))) >> lr_shift);
          int32_t w_next = w_cur - step_dw;
          if (w_next > 127) w_next = 127;
          if (w_next < -127) w_next = -127;
          weights[w_idx] = (int8_t)w_next;
          lfsr_s = LfsrStepSw(lfsr_s);
        }
        coord_seed = LfsrStepSw(coord_seed ^ 0x9E3779B9u);
        ++ocl_result.update_commands;
      }

      PackWeightsTiled(weights, weights_tiled, feature_bytes, class_count);
      dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
      printf("OCL_STEP step=%u mode=v3.2 mu=%d
", step, mu);
    }
  }
#else
  /* ORCA-QZO v2.0 (Legacy): RWH-H64 + CD-SBL64 (zero Softmax) + IOMB (G=2 x K_sub=4) + Hardware SR */
  {
    const uint32_t total_queries = config.steps * 4u;
    const uint32_t g_micro = 2u;
    const uint32_t k_sub = 4u;
    const uint32_t dirs_per_upd = g_micro * k_sub;
    const uint32_t updates = (total_queries >= dirs_per_upd) ? (total_queries / dirs_per_upd) : 1u;
    const int32_t lr_init = 512;
    const int32_t lr_end = 64;
    uint32_t frame_seed = config.seed_base;
    uint32_t h_xor = (LfsrInitSw(frame_seed) >> 16) & 63u;
    uint32_t k_ptr = 0u;
    uint32_t b_ptr = 0u;

    for (uint32_t u = 0; u < updates; ++u) {
      uint32_t dir_frame_seed[8];
      uint32_t dir_h_idx[8];
      int8_t diffs_i8[8][OCL_MAX_CLASSES];
      uint32_t clz_k = 0u;
      uint32_t d_idx = 0u;

      for (uint32_t g = 0; g < g_micro; ++g) {
        uint32_t cls_losses[4][OCL_MAX_CLASSES];
        if (PrepareStepBatch(&config, b_ptr++, input_bytes, feature_bytes,
                             class_count)) {
          return Fail(8);
        }
        for (uint32_t k = 0; k < k_sub; ++k) {
          if (k_ptr == 64u) {
            k_ptr = 0u;
            frame_seed ^= 0x9E3779B9u;
            h_xor = (LfsrInitSw(frame_seed) >> 16) & 63u;
          }
          const uint32_t h_idx = (k_ptr ^ h_xor) & 63u;
          ++k_ptr;
          dir_frame_seed[d_idx] = frame_seed;
          dir_h_idx[d_idx] = h_idx;
          if (EvaluateDirectionOrca(&config, frame_seed, h_idx, class_count,
                                    cls_losses[k])) {
            return Fail(8);
          }
          ++d_idx;
        }
        /* Fixed-shift (ds=3 -> >>3, preserving true magnitude across micro-batches) */
        for (uint32_t c = 0; c < class_count; ++c) {
          int32_t sum_l = 0;
          for (uint32_t k = 0; k < k_sub; ++k) sum_l += (int32_t)cls_losses[k][c];
          for (uint32_t k = 0; k < k_sub; ++k) {
            int32_t num = (int32_t)(k_sub * cls_losses[k][c]) - sum_l;
            /* Round(num / (k_sub * 8)) = Round(num / 32) */
            int32_t val = (num >= 0) ? ((num + 16) >> 5) : -((-num + 16) >> 5);
            if (val > 127) val = 127;
            if (val < -127) val = -127;
            diffs_i8[g * k_sub + k][c] = (int8_t)val;
          }
        }
      }

      const int32_t lr_q8 = (updates > 1u)
                                ? (lr_init + ((lr_end - lr_init) * (int32_t)u) /
                                                 (int32_t)(updates - 1u))
                                : lr_init;
      const int16_t neg_lr_q8 = (int16_t)(-lr_q8);

      for (uint32_t c = 0; c < class_count; ++c) {
        for (uint32_t d = 0; d < dirs_per_upd; ++d) {
          if (UpdateMomentOrca(dir_frame_seed[d], dir_h_idx[d], c, class_count,
                               (d > 0u), diffs_i8[d][c], weight_bytes, &clz_k)) {
            return Fail(9);
          }
          ++ocl_result.update_commands;
        }
        if (UpdateWeightsOrca(weights_tiled, weight_bytes, c, class_count,
                              neg_lr_q8)) {
          return Fail(10);
        }
        ++ocl_result.update_commands;
      }
      UnpackWeightsTiled(weights_tiled, weights, feature_bytes, class_count);
      dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);

      printf("OCL_STEP step=%u lr=%d k=%u\n", u, lr_q8, clz_k);
    }
  }
#endif

  if (EvaluateCached(config.train_count, config.eval_count, input_bytes,
                     feature_bytes, class_count, &after_loss,
                     &after_accuracy)) {
    return Fail(13);
  }
  ocl_result.before_loss_q8 = before_loss;
  ocl_result.after_loss_q8 = after_loss;
  ocl_result.before_accuracy_q8 = before_accuracy;
  ocl_result.after_accuracy_q8 = after_accuracy;
  ocl_result.cycles = soc_get_cycle() - start_cycle;
  for (uint32_t i = 0; i < weight_bytes; ++i)
    ocl_result.changed_weight_count += weights[i] != initial_weights[i];
  ocl_result.complete = 1;
  printf("OCL_RESULT id=%u loss_q8=%u->%u accuracy_q8=%u->%u changed=%u updates=%u cycles=%u\n",
         config.case_id, before_loss, after_loss, before_accuracy,
         after_accuracy, ocl_result.changed_weight_count,
         ocl_result.update_commands, ocl_result.cycles);
  Marker(OCL_NETWORK_END);
  return 0;
}
