// SPDX-License-Identifier: Apache-2.0
#define main existing_engine_main
#include "../s16/engine/main.cpp"
#undef main

static void window_case(Sim& s, int mode, int h, int w, int channels,
                        int kernel, int stride, int pad, int lo, int hi) {
  int oh=(h+2*pad-kernel)/stride+1, ow=(w+2*pad-kernel)/stride+1;
  std::vector<int16_t> input(h*w*channels), expected_values;
  for (size_t i=0; i<input.size(); ++i) {
    static const int values[]={-32768,32767,-101,-3,-2,-1,0,1,2,3,101};
    input[i]=int16_t(values[(i*7+i/channels)%11]);
  }
  for(int y=0;y<oh;y++) for(int x=0;x<ow;x++) for(int ch=0;ch<channels;ch++) {
    int sum=0, maximum=-32768, count=0;
    for(int ky=0;ky<kernel;ky++) for(int kx=0;kx<kernel;kx++) {
      int iy=y*stride+ky-pad, ix=x*stride+kx-pad;
      if(iy<0 || ix<0 || iy>=h || ix>=w) continue;
      int value=input[(iy*w+ix)*channels+ch];
      sum+=value; maximum=std::max(maximum,value); count++;
    }
    require(count>0,"empty window");
    int value=maximum;
    if(mode==0) { int magnitude=std::abs(sum), remainder=magnitude%count; value=magnitude/count;
      if(2*remainder>count || (2*remainder==count && (value&1))) value++;
      if(sum<0)value=-value; }
    expected_values.push_back(int16_t(std::clamp(value,lo,hi)));
  }
  Config c=config(mode ? 2 : 1);c[0]|=0x100;c[2]=0x2000;c[4]=0x60ffe;
  c[9]=uint32_t(lo);c[10]=uint32_t(hi);c[11]=h;c[12]=w;c[13]=channels;
  c[14]=c[15]=kernel;c[16]=oh;c[17]=ow;c[18]=c[19]=stride;c[20]=c[21]=1;
  c[22]=c[23]=pad;c[24]=c[8]=0;
  s.put(c[2],input);size_t bytes=expected_values.size()*2;
  std::fill(s.mem.begin()+c[4]-16,s.mem.begin()+c[4]+bytes+16,0xa5);
  auto expected=s.mem;std::memcpy(expected.data()+c[4],expected_values.data(),bytes);
  s.ranges={{c[2],uint32_t(input.size()*2)}};s.output_base=c[4];s.output_size=bytes;
  auto result=s.execute(c);
  require(s.mem==expected,"window output or guard mismatch mode="+std::to_string(mode)+" channels="+std::to_string(channels));
  require(result.writes==bytes,"window write count mismatch");
  std::printf("WINDOW mode=%s shape=%dx%dx%d kernel=%d stride=%d pad=%d outputs=%zu cycles=%llu\n",
      mode?"MAX":"AVG",h,w,channels,kernel,stride,pad,expected_values.size(),(unsigned long long)result.cycles);
}

int main(int argc,char** argv) {
  Verilated::commandArgs(argc,argv);
  try {
    Sim s;
    for(int mode=0;mode<2;mode++) {
      window_case(s,mode,3,4,3,2,1,0,-32768,32767);
      window_case(s,mode,3,3,17,3,1,1,-100,100);
      window_case(s,mode,4,5,9,2,2,0,-32768,32767);
    }
    s.top.final();std::printf("POOL_WINDOW_PASS cases=6\n");return 0;
  } catch(const std::exception& e) { std::fprintf(stderr,"FAIL: %s\n",e.what());return 1; }
}
