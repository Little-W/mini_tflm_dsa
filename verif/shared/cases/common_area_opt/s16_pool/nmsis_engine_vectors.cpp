#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>
#include "riscv_nnfunctions.h"

int main() {
  struct Shape { int h,w,c,kh,kw,stride,pad,lo,hi; };
  const std::array<Shape,6> shapes{{
    {3,4,1,2,2,1,0,-32768,32767}, {4,5,7,3,3,2,1,-32768,32767},
    {4,4,16,2,2,1,0,-20000,20000}, {4,5,17,3,3,1,1,-32768,32767},
    {3,5,3,2,2,1,0,-40,40}, {5,4,9,3,2,1,1,-32768,32767}
  }};
  std::mt19937 random(945027);
  std::printf("%zu\n",shapes.size()*2);
  for(const auto& shape: shapes) for(int mode=0;mode<2;mode++) {
    const int oh=(shape.h+2*shape.pad-shape.kh)/shape.stride+1;
    const int ow=(shape.w+2*shape.pad-shape.kw)/shape.stride+1;
    std::vector<int16_t> input(size_t(shape.h)*shape.w*shape.c), output(size_t(oh)*ow*shape.c);
    for(size_t index=0;index<input.size();index++)
      input[index]=(index%19==0) ? int16_t(-32768) : (index%23==0) ? int16_t(32767) : int16_t(random());
    nmsis_nn_context context{};nmsis_nn_pool_params params{};
    params.stride.h=params.stride.w=shape.stride;params.padding.h=params.padding.w=shape.pad;
    params.activation.min=shape.lo;params.activation.max=shape.hi;
    nmsis_nn_dims in{1,shape.h,shape.w,shape.c},filter{1,shape.kh,shape.kw,shape.c},out{1,oh,ow,shape.c};
    auto status=mode ? riscv_max_pool_s16(&context,&params,&in,input.data(),&filter,&out,output.data()) :
                       riscv_avgpool_s16(&context,&params,&in,input.data(),&filter,&out,output.data());
    if(status!=RISCV_NMSIS_NN_SUCCESS) std::abort();
    std::printf("%d %d %d %d %d %d %d %d %d %d %d %d\n",shape.h,shape.w,shape.c,shape.kh,shape.kw,
                shape.stride,shape.pad,shape.lo,shape.hi,oh,ow,mode);
    for(auto value:input) std::printf("%d ",int(value));std::printf("\n");
    for(auto value:output) std::printf("%d ",int(value));std::printf("\n");
  }
}
