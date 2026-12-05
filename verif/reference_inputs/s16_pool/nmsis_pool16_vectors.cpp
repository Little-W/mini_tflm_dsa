#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>
#include "riscv_nnfunctions.h"

int main() {
  std::mt19937 rng(89137);
  nmsis_nn_context ctx{};
  for (int test=0; test<320; ++test) {
    const int mode=test&1;
    const int taps=1+int(rng()%9);
    const unsigned active=test%19==0 ? 0 :
        (test%7==0 ? (rng() & 0xffffu) : (1u << (1+rng()%16))-1);
    const int lower=(test%3==0) ? -10000 : -32768;
    const int upper=(test%3==0) ? 12000 : 32767;
    std::vector<int> valid(taps);
    std::vector<unsigned> masks(taps);
    std::vector<int16_t> values(taps*16);
    std::vector<int16_t> compact[16];
    for (int tap=0;tap<taps;tap++) {
      valid[tap]=test%17==0 ? 0 : (rng()%4!=0);
      masks[tap]=active & ((test%5==0) ? rng() : 0xffffu);
      for (int lane=0;lane<16;lane++) {
        values[16*tap+lane]=(test%31==0) ? int16_t((tap&1) ? -32768 : 32767) : int16_t(rng());
        if (valid[tap] && (masks[tap] & (1u<<lane))) compact[lane].push_back(values[16*tap+lane]);
      }
    }
    bool error=active==0;
    nmsis_nn_pool_params params{};
    params.stride.h=params.stride.w=1;
    params.activation.min=lower; params.activation.max=upper;
    nmsis_nn_dims output{1,1,1,1};
    int16_t results[16]{};
    for (int lane=0;lane<16;lane++) {
      if (!(active & (1u<<lane))) continue;
      const int count=int(compact[lane].size());
      if (count==0) { error=true; continue; }
      nmsis_nn_dims input{1,1,count,1}, filter{1,1,count,1};
      auto status=mode ? riscv_avgpool_s16(&ctx,&params,&input,compact[lane].data(),&filter,&output,&results[lane])
                       : riscv_max_pool_s16(&ctx,&params,&input,compact[lane].data(),&filter,&output,&results[lane]);
      if (status!=RISCV_NMSIS_NN_SUCCESS) std::abort();
    }
    std::printf("%d %d %u %d %d %d %d\n",test,mode,active,taps,lower,upper,int(error));
    for (int lane=0;lane<16;lane++) std::printf("%d%c",int(results[lane]),lane==15?'\n':' ');
    for (int tap=0;tap<taps;tap++) {
      std::printf("%d %u",valid[tap],masks[tap]);
      for (int lane=0;lane<16;lane++) std::printf(" %d",int(values[tap*16+lane]));
      std::printf("\n");
    }
  }
}
