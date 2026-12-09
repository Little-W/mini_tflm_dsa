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
#define OCL_DATA_ADDRESS 0x00180000u
#define OCL_CONFIG_ADDRESS 0x001e0000u
#define OCL_MAX_INPUT_BYTES 256u
#define OCL_MAX_FEATURE_BYTES 64u
#define OCL_MAX_CLASSES 10u
#define OCL_MAX_WEIGHT_BYTES (OCL_MAX_FEATURE_BYTES * OCL_MAX_CLASSES)
#define OCL_NPU_TILE 16u
#define OCL_MAX_STEPS 40u
#define OCL_MAX_BATCH 24u
#define OCL_MAX_CACHED_SAMPLES 256u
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

extern uint32_t soc_get_cycle(void);

static volatile const ocl_config_t* Config(void) {
  return (volatile const ocl_config_t*)OCL_CONFIG_ADDRESS;
}

static const uint8_t* SampleRecord(uint32_t index, uint32_t record_bytes) {
  return (const uint8_t*)(uintptr_t)OCL_DATA_ADDRESS +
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

static uint32_t DirectionSeed(const ocl_config_t* config, uint32_t step,
                              uint32_t direction) {
  return config->seed_base ^ (step * 0x01010013u) ^
         (direction * 0x13572469u);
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

static int EvaluateDirection(const ocl_config_t* config, uint32_t step,
                             uint32_t direction, uint32_t class_count,
                             uint32_t* loss_sum) {
  const uint32_t seed = DirectionSeed(config, step, direction);
  uint64_t total_loss = 0;
  uint32_t offset = 0u;
  /* In WS mode with rows <= 16 and channels <= 16, weights are loaded once per
   * GEMM so all samples in the chunk share the exact same perturbed weights. */
  while (offset < config->batch_size) {
    const uint32_t chunk = (config->batch_size - offset > OCL_NPU_TILE)
                               ? OCL_NPU_TILE
                               : (config->batch_size - offset);
    SetSeed(seed);
    dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_PERTURB_ENABLE);
    if (tflm_learning_invoke_batch(batch_features[offset], chunk,
                                   batch_probabilities)) {
      dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
      return -1;
    }
    for (uint32_t i = 0; i < chunk; ++i) {
      total_loss += SampleLoss(&batch_probabilities[i * class_count],
                               batch_labels[offset + i]);
    }
    offset += chunk;
  }
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_NORMAL);
  *loss_sum = (uint32_t)total_loss;
  return 0;
}

static int UpdateMoment(const ocl_config_t* config, uint32_t step,
                        uint32_t direction, int8_t difference,
                        uint32_t weight_bytes, uint32_t* clz_k) {
  SetSeed(DirectionSeed(config, step, direction));
  dsa_reg_write(NPU_REG_ZO_SCALAR, (uint32_t)(uint8_t)difference);
  dsa_reg_write(NPU_REG_LHS_BASE, (uint32_t)(uintptr_t)moment);
  dsa_reg_write(NPU_REG_DST_BASE, (uint32_t)(uintptr_t)moment);
  dsa_reg_write(NPU_REG_VECTOR_OP, DSA_VECTOR_OP_ADD_S8);
  dsa_reg_write(NPU_REG_VECTOR_LENGTH, weight_bytes);
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_EMA);
  if (RunVector()) return -1;
  *clz_k = dsa_reg_read(NPU_REG_ZO_CLZ_STAT) & 0x1fu;
  return 0;
}

static int UpdateWeights(int8_t* dst_weights, uint32_t weight_bytes,
                         int16_t neg_lr_q8) {
  dsa_reg_write(NPU_REG_LHS_BASE, (uint32_t)(uintptr_t)moment);
  dsa_reg_write(NPU_REG_RHS_BASE, (uint32_t)(uintptr_t)dst_weights);
  dsa_reg_write(NPU_REG_DST_BASE, (uint32_t)(uintptr_t)dst_weights);
  dsa_reg_write(NPU_REG_VECTOR_OP, DSA_VECTOR_OP_ADD_S8);
  dsa_reg_write(NPU_REG_VECTOR_LENGTH, weight_bytes);
  dsa_reg_write(NPU_REG_ACT_MIN, (uint32_t)-127);
  dsa_reg_write(NPU_REG_ACT_MAX, 127u);
  dsa_reg_write(NPU_REG_ZO_SCALAR, (uint32_t)(uint16_t)neg_lr_q8 << 8);
  dsa_reg_write(NPU_REG_ZO_CTRL, NPU_ZO_MODE_UPDATE);
  return RunVector();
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
  if (model_address < 0x00100000u || model_address >= OCL_DATA_ADDRESS ||
      (model_address & 3u)) {
    return Fail(4);
  }
  if (backbone_address != 0u &&
      (backbone_address < 0x00100000u || backbone_address >= OCL_DATA_ADDRESS ||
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

  for (uint32_t step = 0; step < config.steps; ++step) {
    uint32_t direction_loss[4] = {0, 0, 0, 0};
    int8_t differences[4];
    uint64_t loss_sum = 0;
    uint32_t max_abs = 1;
    uint32_t clz_k = 0;
    if (PrepareStepBatch(&config, step, input_bytes, feature_bytes,
                         class_count)) {
      return Fail(8);
    }

    for (uint32_t direction = 0; direction < 4; ++direction) {
      if (EvaluateDirection(&config, step, direction, class_count,
                            &direction_loss[direction])) {
        return Fail(8);
      }
      loss_sum += direction_loss[direction];
    }

    for (uint32_t direction = 0; direction < 4; ++direction) {
      const int32_t advantage = (int32_t)(4u * direction_loss[direction]) -
                                (int32_t)loss_sum;
      const uint32_t magnitude = advantage < 0 ? (uint32_t)-advantage
                                               : (uint32_t)advantage;
      if (magnitude > max_abs) max_abs = magnitude;
    }
    for (uint32_t direction = 0; direction < 4; ++direction) {
      const int32_t advantage = (int32_t)(4u * direction_loss[direction]) -
                                (int32_t)loss_sum;
      int32_t scaled = (advantage * 127) / (int32_t)max_abs;
      if (scaled > 127) scaled = 127;
      if (scaled < -127) scaled = -127;
      differences[direction] = (int8_t)scaled;
    }

    for (uint32_t direction = 0; direction < 4; ++direction) {
      if (UpdateMoment(&config, step, direction, differences[direction],
                       weight_bytes, &clz_k)) {
        return Fail(9);
      }
      ++ocl_result.update_commands;
    }

    if (UpdateWeights(weights_tiled, weight_bytes, (int16_t)config.neg_lr_q8)) {
      return Fail(10);
    }
    UnpackWeightsTiled(weights_tiled, weights, feature_bytes, class_count);
    ++ocl_result.update_commands;

    printf("OCL_STEP step=%u loss=%u,%u,%u,%u diff=%d,%d,%d,%d k=%u\n",
           step, direction_loss[0], direction_loss[1], direction_loss[2],
           direction_loss[3], differences[0], differences[1],
           differences[2], differences[3], clz_k);
  }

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
