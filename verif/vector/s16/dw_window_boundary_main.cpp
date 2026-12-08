// SPDX-License-Identifier: Apache-2.0
#define main existing_engine_main
#include "engine/main.cpp"
#undef main

static void depthwise_case(Sim& s,int h,int w,int channels,int kh,int kw,int stride,
                           int top_pad,int left_pad,int oh,int ow,bool cancel) {
  std::printf("DW_WINDOW_START shape=%dx%dx%d restart=%d\n",h,w,channels,int(cancel));
  std::vector<int16_t> input(h*w*channels),expected_values;
  std::vector<int8_t> weights(kh*kw*channels);
  std::vector<int64_t> bias(channels);
  std::vector<int32_t> multiplier(channels,0x40000000),shift(channels,1);
  for(size_t i=0;i<input.size();i++)input[i]=int16_t(int((i*719+37)%2001)-1000);
  for(size_t i=0;i<weights.size();i++)weights[i]=int8_t(int((i*5+3)%7)-3);
  for(int ch=0;ch<channels;ch++)bias[ch]=(ch-8)*101;
  for(int y=0;y<oh;y++)for(int x=0;x<ow;x++)for(int ch=0;ch<channels;ch++) {
    int64_t sum=bias[ch];
    for(int ky=0;ky<kh;ky++)for(int kx=0;kx<kw;kx++) {
      int iy=y*stride+ky-top_pad,ix=x*stride+kx-left_pad;
      if(iy>=0 && iy<h && ix>=0 && ix<w)
        sum+=int32_t(input[(iy*w+ix)*channels+ch])*int32_t(weights[(ky*kw+kx)*channels+ch]);
    }
    expected_values.push_back(int16_t(std::clamp<int64_t>(sum,-17000,17000)));
  }
  Config c=config(0);c[0]|=256;c[2]=0xffe;c[3]=0x20003;c[4]=0x60ffe;
  c[5]=0x30000;c[6]=0x40000;c[7]=0x50000;c[8]=0;c[9]=uint32_t(-17000);c[10]=17000;
  c[11]=h;c[12]=w;c[13]=channels;c[14]=kh;c[15]=kw;c[16]=oh;c[17]=ow;
  c[18]=c[19]=stride;c[20]=c[21]=1;c[22]=top_pad;c[23]=left_pad;c[24]=0;
  s.put(c[2],input);s.put(c[3],weights);s.put(c[5],bias);s.put(c[6],multiplier);s.put(c[7],shift);
  s.ranges={{c[2],uint32_t(input.size()*sizeof(input[0]))},
            {c[3],uint32_t(weights.size()*sizeof(weights[0]))},
            {c[5],uint32_t(bias.size()*sizeof(bias[0]))},
            {c[6],uint32_t(multiplier.size()*sizeof(multiplier[0]))},
            {c[7],uint32_t(shift.size()*sizeof(shift[0]))}};
  s.output_base=c[4];s.output_size=expected_values.size()*2;
  if(cancel) {
    s.abort_on_write_address=true;s.abort_sent=false;
    try { s.execute(c,2,true,30000); }
    catch(...) {
      std::fprintf(stderr,"DW_ABORT_STATE sent=%d sim_abort=%d cycles=%llu done=%d error=%d reads=%zu writes=%zu responses=%zu\n",
          int(s.abort_sent),int(s.top.sim_abort),(unsigned long long)s.top.stat_cycles,int(s.top.done_valid),
          int(s.top.error),s.reads.size(),s.writes.size(),s.responses.size());
      throw;
    }
    require(s.abort_sent,"write abort was not observed");
    s.abort_on_write_address=false;s.top.sim_abort=0;s.tick();
  }
  std::fill(s.mem.begin()+c[4]-16,s.mem.begin()+c[4]+s.output_size+16,0xa5);
  auto expected=s.mem;std::memcpy(expected.data()+c[4],expected_values.data(),s.output_size);
  Result result{};
  try { result=s.execute(c,0,true,30000); }
  catch(...) {
    std::fprintf(stderr,"DW_STATE cycles=%llu compute=%llu wait=%llu window=%llu/%llu requests=%llu completed=%llu reads=%zu writes=%zu responses=%zu\n",
        (unsigned long long)s.top.stat_cycles,(unsigned long long)s.top.stat_compute,(unsigned long long)s.top.stat_dma_wait,
        (unsigned long long)s.top.observed_window_elements,(unsigned long long)s.top.expected_window_elements,
        (unsigned long long)s.top.window_requests,(unsigned long long)s.top.window_completions,
        s.reads.size(),s.writes.size(),s.responses.size());
    throw;
  }
  require(s.mem==expected,"depthwise output or guard mismatch");
  require(result.writes==s.output_size,"depthwise output byte count mismatch");
  std::printf("DW_WINDOW shape=%dx%dx%d kernel=%dx%d stride=%d pad_top=%d pad_left=%d outputs=%zu cycles=%llu restart=%d\n",
      h,w,channels,kh,kw,stride,top_pad,left_pad,expected_values.size(),(unsigned long long)result.cycles,int(cancel));
}

int main(int argc,char** argv) {
  std::setvbuf(stdout,nullptr,_IONBF,0);
  Verilated::commandArgs(argc,argv);
  try {
    Sim s;
    if(argc>=2 && argv[1][0]!='+') {
      int selection=std::stoi(argv[1]);
      if(selection==0)depthwise_case(s,2,3,3,1,1,1,0,0,2,3,false);
      else if(selection==1)depthwise_case(s,2,3,9,1,1,1,0,0,2,3,false);
      else if(selection==2)depthwise_case(s,2,3,31,1,1,1,0,0,2,3,false);
      else if(selection==3)depthwise_case(s,3,5,17,3,2,1,1,0,2,5,false);
      else if(selection==4)depthwise_case(s,4,7,9,2,3,2,0,1,2,3,true);
      else if(selection==5)depthwise_case(s,3,5,3,3,2,1,1,0,2,5,true);
      else if(selection==6)depthwise_case(s,2,3,8,1,1,1,0,0,2,3,false);
      else if(selection==7)depthwise_case(s,1,1,9,1,1,1,0,0,1,1,false);
      else if(selection==8)depthwise_case(s,2,3,3,1,1,1,0,0,2,3,true);
      else if(selection==9)depthwise_case(s,1,1,3,1,1,1,0,0,1,1,true);
      else throw std::runtime_error("invalid case selection");
      s.top.final();std::printf("DW_WINDOW_SINGLE_PASS case=%d\n",selection);return 0;
    }
    depthwise_case(s,2,3,31,1,1,1,0,0,2,3,false);
    depthwise_case(s,3,5,17,3,2,1,1,0,2,5,false);
    depthwise_case(s,4,7,9,2,3,2,0,1,2,3,true);
    s.top.final();std::printf("DW_WINDOW_BOUNDARY_PASS cases=3\n");return 0;
  } catch(const std::exception& e) { std::fprintf(stderr,"FAIL: %s\n",e.what());return 1; }
}
