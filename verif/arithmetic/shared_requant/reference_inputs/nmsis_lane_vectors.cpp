#include <algorithm>
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include "riscv_nnsupportfunctions.h"

int main(int argc,char** argv) {
  const uint64_t seed=argc>1 ? std::strtoull(argv[1],nullptr,0) : 978451;
  std::mt19937_64 random(seed);
  for(int index=0;index<201784;index++) {
    const uint64_t bits=random()&UINT64_C(0xffffffffffff);
    int64_t value=(bits&UINT64_C(0x800000000000)) ? int64_t(bits)-INT64_C(0x1000000000000) : int64_t(bits);
    int32_t multiplier=int32_t(random());
    int32_t shift=int32_t(random()%39)-31;
    if(index==0){value=INT64_C(4295098368);multiplier=INT32_C(0x40008000);shift=-17;}
    if(index==1){value=-(INT64_C(1)<<47);multiplier=INT32_MIN;shift=7;}
    if(index==2){value=(INT64_C(1)<<47)-1;multiplier=INT32_MAX;shift=-31;}
    const int32_t low=(index%3==0) ? -20000 : -32768;
    const int32_t high=(index%3==0) ? 17000 : 32767;
    const int32_t scaled=riscv_nn_requantize_s64(value,REDUCE_MULTIPLIER(multiplier),shift);
    const int16_t result=int16_t(std::clamp(scaled,low,high));
    std::printf("%016" PRIx64 " %08" PRIx32 " %02" PRIx32 " %04" PRIx16 " %04" PRIx16 " %04" PRIx16 "\n",
                uint64_t(value),uint32_t(multiplier),uint32_t(shift)&127u,uint16_t(low),uint16_t(high),uint16_t(result));
  }
}
