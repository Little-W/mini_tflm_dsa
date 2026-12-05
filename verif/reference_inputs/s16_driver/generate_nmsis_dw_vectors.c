/* 直接调用 NMSIS INT16 深度卷积及量化函数，输出确定性的十六进制测试数据。 */
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "riscv_nnfunctions.h"
#include "riscv_nnsupportfunctions.h"

static uint64_t state=UINT64_C(0x5e8a9714c32db607);
static uint64_t next(void) {state^=state<<13;state^=state>>7;state^=state<<17;return state;}
static void emit(FILE* f,int16_t input,int8_t weight,int64_t bias,int32_t multiplier,int32_t shift,
                 unsigned *ties,unsigned *edge,unsigned *negative)
{
    nmsis_nn_context ctx={0};nmsis_nn_dims dims={1,1,1,1};nmsis_nn_dw_conv_params p={0};
    nmsis_nn_per_channel_quant_params q={&multiplier,&shift};int16_t output=0;
    p.ch_mult=1;p.stride.h=p.stride.w=p.dilation.h=p.dilation.w=1;
    p.activation.min=INT16_MIN;p.activation.max=INT16_MAX;
    const int64_t acc=bias+(int64_t)input*weight;
    if(acc<-(INT64_C(1)<<47) || acc>(INT64_C(1)<<47)-1 || shift< -31 || shift>7) abort();
    const int32_t reduced=REDUCE_MULTIPLIER(multiplier);
    const int64_t product=acc*(int64_t)reduced;
    const uint64_t mag=product<0 ? (uint64_t)(-product) : (uint64_t)product;
    const int right=15-shift;
    if((mag & ((UINT64_C(1)<<right)-1))==(UINT64_C(1)<<(right-1))) ++*ties;
    if(acc==-(INT64_C(1)<<47) || acc==(INT64_C(1)<<47)-1) ++*edge;
    if(acc<0) ++*negative;
    if(riscv_depthwise_conv_s16(&ctx,&p,&q,&dims,&input,&dims,&weight,&dims,&bias,&dims,&output)!=RISCV_NMSIS_NN_SUCCESS) abort();
    fprintf(f,"%04" PRIx16 " %02" PRIx8 " %016" PRIx64 " %08" PRIx32 " %04" PRIx16 " %02x %04" PRIx16 "\n",
            (uint16_t)input,(uint8_t)weight,(uint64_t)bias,(uint32_t)multiplier,(uint16_t)reduced,
            (unsigned)shift&0x7f,(uint16_t)output);
}
int main(int argc,char** argv)
{
    if(argc<2 || argc>3) {fprintf(stderr,"usage: %s output.txt [--midpoints]\n",argv[0]);return 2;}
    FILE* f=fopen(argv[1],"w");if(!f) {perror(argv[1]);return 2;}
    const int64_t bounds[]={-(INT64_C(1)<<47),-(INT64_C(1)<<47)+1,-3,-1,0,1,3,(INT64_C(1)<<47)-2,(INT64_C(1)<<47)-1};
    const int32_t mults[]={INT32_MIN,-1073741824,-1,0,1,1073741824,1073774592,INT32_MAX};
    const int32_t shifts[]={-31,-17,-1,0,1,7};
    unsigned ties=0,edge=0,negative=0,total=0;
    if(argc==3) {
      if(strcmp(argv[2],"--midpoints")) return 2;
      for(int32_t s=-31;s<=7;++s) for(unsigned k=0;k<256;++k) {
        const uint64_t unit=UINT64_C(1)<<(14-s);
        const uint64_t mag=(2u*k+1u)*unit;
        if(mag+1 >= (UINT64_C(1)<<47)) continue;
        for(int sign=-1;sign<=1;sign+=2) for(int delta=-1;delta<=1;++delta)
          for(int factor=-1;factor<=1;factor+=2) {
            const int64_t acc=sign*(int64_t)mag+delta;
            emit(f,0,0,acc,factor*INT32_C(65536),s,&ties,&edge,&negative);++total;
          }
      }
      if(fclose(f)!=0) return 2;
      printf("NMSIS_DW_MIDPOINT_VECTORS count=%u midpoint=%u boundary=%u negative_acc=%u\n",total,ties,edge,negative);
      return 0;
    }
    for(unsigned a=0;a<sizeof(bounds)/sizeof(bounds[0]);++a)
      for(unsigned m=0;m<sizeof(mults)/sizeof(mults[0]);++m)
        for(unsigned s=0;s<sizeof(shifts)/sizeof(shifts[0]);++s) {
            emit(f,0,0,bounds[a],mults[m],shifts[s],&ties,&edge,&negative);++total;
        }
    for(unsigned i=0;i<100000;++i) {
        int16_t x=(int16_t)next();int8_t w=(int8_t)next();
        int64_t acc=(int64_t)(next()&((UINT64_C(1)<<48)-1))-(INT64_C(1)<<47);
        int64_t bias=acc-(int64_t)x*w;
        int32_t m=(int32_t)next(),s=(int32_t)(next()%39u)-31;
        emit(f,x,w,bias,m,s,&ties,&edge,&negative);++total;
    }
    if(fclose(f)!=0) return 2;
    printf("NMSIS_DW_VECTORS count=%u midpoint=%u boundary=%u negative_acc=%u\n",total,ties,edge,negative);
    return 0;
}
