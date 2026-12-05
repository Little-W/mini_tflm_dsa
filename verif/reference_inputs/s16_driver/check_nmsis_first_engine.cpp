// 使用仓库 NMSIS INT16 深度卷积内核检查双通道测试数据。
#include <cassert>
#include <cstdint>
#include <cstdio>
#include "riscv_nnfunctions.h"

int main() {
    const int16_t input[]={100,-50};
    const int8_t filter[]={2,3};
    const int64_t bias[]={0,0};
    int32_t multiplier[]={0x40000000,0x40000000},shift[]={1,1};
    int16_t output[]={0,0};
    nmsis_nn_context context{};
    nmsis_nn_dims input_dims{1,1,1,2},filter_dims{1,1,1,2},output_dims{1,1,1,2},bias_dims{1,1,1,2};
    nmsis_nn_dw_conv_params params{};
    params.ch_mult=1;params.stride.h=params.stride.w=1;
    params.dilation.h=params.dilation.w=1;params.activation.min=-32768;params.activation.max=32767;
    nmsis_nn_per_channel_quant_params quant{multiplier,shift};
    const auto status=riscv_depthwise_conv_s16(&context,&params,&quant,&input_dims,input,
        &filter_dims,filter,&bias_dims,bias,&output_dims,output);
    assert(status==RISCV_NMSIS_NN_SUCCESS && output[0]==200 && output[1]==-150);
    std::printf("NMSIS_S16_TWO_CHANNEL_PASS status=%d output=[%d,%d]\n",status,output[0],output[1]);
}
