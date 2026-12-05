// 直接比较仓库中的 TFLM 与 NMSIS INT16 池化实现。
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "riscv_nnfunctions.h"
#include "tensorflow/lite/kernels/internal/reference/integer_ops/pooling.h"

static uint32_t seed=0x695a3761u;
static uint32_t next() {seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;return seed;}
static unsigned checked=0,values=0,padded=0,multibatch=0,negatives=0;
static void run(int batches,int h,int w,int channels,int kh,int kw,int ph,int pw,int sh,int sw,
                int lo,int hi,const std::vector<int16_t>& input) {
    const int oh=(h+2*ph-kh)/sh+1,ow=(w+2*pw-kw)/sw+1;
    assert(oh>0 && ow>0 && (oh-1)*sh<h+ph && (ow-1)*sw<w+pw && ph<kh && pw<kw);
    const int32_t id[]={batches,h,w,channels},od[]={batches,oh,ow,channels};
    tflite::PoolParams tp{};tp.stride_height=sh;tp.stride_width=sw;tp.filter_height=kh;tp.filter_width=kw;
    tp.padding_values.height=ph;tp.padding_values.width=pw;tp.quantized_activation_min=lo;tp.quantized_activation_max=hi;
    nmsis_nn_pool_params np{};np.stride.h=sh;np.stride.w=sw;np.padding.h=ph;np.padding.w=pw;
    np.activation.min=lo;np.activation.max=hi;
    nmsis_nn_dims in{batches,h,w,channels},out{batches,oh,ow,channels},filter{1,kh,kw,channels};
    nmsis_nn_context ctx{};
    std::vector<int16_t> expected((size_t)batches*oh*ow*channels),actual(expected.size());
    const tflite::RuntimeShape is(4,id),os(4,od);
    assert(tflite::reference_integer_ops::AveragePool(tp,is,input.data(),os,expected.data()));
    assert(riscv_avgpool_s16(&ctx,&np,&in,input.data(),&filter,&out,actual.data())==RISCV_NMSIS_NN_SUCCESS);
    if(actual!=expected) {std::fprintf(stderr,"AVG mismatch test=%u\n",checked);std::abort();}
    for(int16_t value:expected) negatives+=value<0;
    values+=expected.size();
    tflite::reference_integer_ops::MaxPool(tp,is,input.data(),os,expected.data());
    assert(riscv_max_pool_s16(&ctx,&np,&in,input.data(),&filter,&out,actual.data())==RISCV_NMSIS_NN_SUCCESS);
    if(actual!=expected) {std::fprintf(stderr,"MAX mismatch test=%u\n",checked);std::abort();}
    values+=expected.size();++checked;padded+=ph||pw;multibatch+=batches>1;
}
int main() {
    run(1,1,5,1,1,2,0,0,1,1,-32768,32767,{0,1,2,-1,-2});
    run(1,2,2,1,3,3,1,1,1,1,-32768,32767,{-32768,32767,-1,0});
    run(2,1,2,1,1,2,0,0,1,1,-32768,32767,{0,1,-2,-1});
    for(unsigned i=0;i<20000;++i) {
        int h=1+next()%7,w=1+next()%7,c=1+next()%5,n=1+next()%2;
        int kh=1+next()%5,kw=1+next()%5,ph=next()%kh,pw=next()%kw,sh=1+next()%3,sw=1+next()%3;
        if(h+2*ph<kh || w+2*pw<kw) continue;
        int oh=(h+2*ph-kh)/sh+1,ow=(w+2*pw-kw)/sw+1;
        if((oh-1)*sh>=h+ph || (ow-1)*sw>=w+pw) continue;
        int lo=(int16_t)next(),hi=(int16_t)next();if(lo>hi) {int t=lo;lo=hi;hi=t;}
        std::vector<int16_t> input((size_t)n*h*w*c);for(auto& x:input) x=(int16_t)next();
        run(n,h,w,c,kh,kw,ph,pw,sh,sw,lo,hi,input);
    }
    std::printf("TFLM_NMSIS_POOL_PASS cases=%u values=%u padded=%u multibatch=%u negative_average=%u\n",
                checked,values,padded,multibatch,negatives);
    // 无有效输入的窗口不属于正常池化几何；记录两种最大池化的实际行为。
    const int32_t one[]={1,1,1,1};const int16_t input[]={100};int16_t a=12345,b=12345;
    tflite::PoolParams tp{};tp.stride_width=tp.stride_height=1;tp.filter_width=tp.filter_height=1;
    tp.padding_values.width=tp.padding_values.height=2;tp.quantized_activation_min=-32768;tp.quantized_activation_max=32767;
    nmsis_nn_context ctx{};nmsis_nn_pool_params np{};np.stride.h=np.stride.w=1;np.padding.h=np.padding.w=2;
    np.activation.min=-32768;np.activation.max=32767;nmsis_nn_dims d{1,1,1,1};
    tflite::reference_integer_ops::MaxPool(tp,tflite::RuntimeShape(4,one),input,tflite::RuntimeShape(4,one),&a);
    assert(riscv_max_pool_s16(&ctx,&np,&d,input,&d,&d,&b)==RISCV_NMSIS_NN_SUCCESS);
    std::printf("MAX_EMPTY_WINDOW TFLM=%d NMSIS=%d initial=12345\n",a,b);
    assert(a==-32768 && b==12345);
}
