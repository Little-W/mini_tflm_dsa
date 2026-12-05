/* SPDX-License-Identifier: Apache-2.0 */
#include "riscv_nnfunctions.h"
#include "tensorflow/lite/micro/kernels/nmsis_nn/s16_dispatch.h"
#include <cassert>

static int calls, started_value;
static uint32_t returned_status;
extern "C" uint32_t dsa_vector_s16_try(const dsa_vector_config_t* c,
                                       const dsa_vector_s16_buffers_t* b, int* started) {
  ++calls;
  assert(c->vector_s16 == 1 && c->input_c == 2 && c->kernel_h == 1);
  assert(b->input && b->output);
  *started=started_value;
  return returned_status;
}

int main() {
  nmsis_nn_dims in{1,1,1,2}, filter{1,1,1,2}, out{1,1,1,2};
  int16_t input[2] = {}, output[2] = {};
  int8_t weights[2] = {};
  int32_t mult[2] = {}, shift[2] = {};
  auto call = [&] {
    return tflite::nmsis_nn::TrySpatialS16(DSA_VECTOR_OP_DW_S8,in,filter,out,
        1,1,1,1,0,0,-32768,32767,input,weights,nullptr,mult,shift,output);
  };
  returned_status=DSA_ERR_UNSUPPORTED; started_value=0;
  assert(call()==0 && calls==1);
  returned_status=DSA_SUCCESS; started_value=1;
  assert(call()==1 && calls==2);
  returned_status=DSA_ERR_TIMEOUT; started_value=1;
  assert(call()==-1 && calls==3);
  in.n=2;
  assert(call()==0 && calls==3);
  in.n=1; out.c=3;
  assert(call()==0 && calls==3);
  in={1,2,2,2}; filter={1,2,2,1}; out={1,1,1,2};
  const int16_t global_input[8]={-3,1,-2,2,-1,3,0,4};
  nmsis_nn_context ctx{};
  nmsis_nn_pool_params params{};
  params.stride.h=params.stride.w=1;
  params.activation.min=-32768; params.activation.max=32767;
  for (uint32_t op : {uint32_t(DSA_VECTOR_OP_AVGPOOL_S8), uint32_t(DSA_VECTOR_OP_MAXPOOL_S8)}) {
    const int result=tflite::nmsis_nn::TrySpatialS16(op,in,filter,out,1,1,1,1,0,0,
        -32768,32767,global_input,nullptr,nullptr,nullptr,nullptr,output);
    assert(result==0 && calls==3);
    const auto status=op==DSA_VECTOR_OP_AVGPOOL_S8 ?
        riscv_avgpool_s16(&ctx,&params,&in,global_input,&filter,&out,output) :
        riscv_max_pool_s16(&ctx,&params,&in,global_input,&filter,&out,output);
    assert(status==RISCV_NMSIS_NN_SUCCESS);
    assert(output[0]==(op==DSA_VECTOR_OP_AVGPOOL_S8 ? -2 : 0));
    assert(output[1]==(op==DSA_VECTOR_OP_AVGPOOL_S8 ? 2 : 4));
  }
  return 0;
}
