// 对同一组输入分别执行 TFLM 和 NMSIS 的深度卷积实现。
#include <cassert>
#include <cstdint>
#include <cstdio>
#include "riscv_nnfunctions.h"
#include "tensorflow/lite/kernels/internal/reference/integer_ops/depthwise_conv.h"

int main() {
    const int32_t dims[]={1,1,1,1}, bias_dim[]={1};
    const int16_t input[]={0};const int8_t filter[]={0};
    const int64_t bias[]={INT64_C(4295098368)};
    int32_t multiplier[]={INT32_C(1073774592)},shift[]={-17};
    int16_t tflm=0,nmsis=0;
    tflite::DepthwiseParams tp{};tp.depth_multiplier=1;tp.stride_height=tp.stride_width=1;
    tp.dilation_height_factor=tp.dilation_width_factor=1;tp.quantized_activation_min=-32768;tp.quantized_activation_max=32767;
    tflite::reference_integer_ops::DepthwiseConvPerChannel(tp,multiplier,shift,tflite::RuntimeShape(4,dims),input,
        tflite::RuntimeShape(4,dims),filter,tflite::RuntimeShape(1,bias_dim),bias,tflite::RuntimeShape(4,dims),&tflm);
    nmsis_nn_dw_conv_params np{};np.ch_mult=1;np.stride.h=np.stride.w=1;np.dilation.h=np.dilation.w=1;
    np.activation.min=-32768;np.activation.max=32767;
    nmsis_nn_context context{};nmsis_nn_dims shape{1,1,1,1};nmsis_nn_per_channel_quant_params q{multiplier,shift};
    const auto status=riscv_depthwise_conv_s16(&context,&np,&q,&shape,input,&shape,filter,&shape,bias,&shape,&nmsis);
    assert(status==RISCV_NMSIS_NN_SUCCESS);
    std::printf("TFLM_REFERENCE=%d NMSIS_S16=%d\n",tflm,nmsis);
    assert(tflm==16385 && nmsis==16384);
    uint32_t random=0x6f2319ad;unsigned nonsaturated=0;
    auto next=[&]() {random=random*1664525u+1013904223u;return random;};
    for (int i=0;i<10000;++i) {
        const int16_t x=static_cast<int16_t>(next());
        const int8_t w=static_cast<int8_t>(next());
        const int64_t b=static_cast<int32_t>(next())/8;
        multiplier[0]=static_cast<int32_t>((next()%32768u)<<16);
        shift[0]=static_cast<int32_t>(next()%39u)-31;
        tflite::reference_integer_ops::DepthwiseConvPerChannel(tp,multiplier,shift,tflite::RuntimeShape(4,dims),&x,
            tflite::RuntimeShape(4,dims),&w,tflite::RuntimeShape(1,bias_dim),&b,tflite::RuntimeShape(4,dims),&tflm);
        assert(riscv_depthwise_conv_s16(&context,&np,&q,&shape,&x,&shape,&w,&shape,&b,&shape,&nmsis)==RISCV_NMSIS_NN_SUCCESS);
        if(tflm!=nmsis) {std::fprintf(stderr,"mismatch %d: %d %d\n",i,tflm,nmsis);return 1;}
        nonsaturated += tflm>-32768 && tflm<32767;
    }
    std::printf("TFLM_NMSIS_EXACT_Q15_PASS count=10000 non_saturated=%u\n",nonsaturated);
}
