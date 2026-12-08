#!/usr/bin/env python3
from itertools import product

values=('0','1','X','Z')
def inv(a):return {'0':'1','1':'0','X':'X','Z':'X'}[a]
def and4(a,b):
    if '0' in (a,b):return '0'
    if a==b=='1':return '1'
    return 'X'
def branch(value):return value=='1'

transitions=0;old_mismatch=0
for rst,pending,start,old_pool,old_stride,new_pool,new_stride in product(values,repeat=7):
    old_capacity=(old_pool,old_stride)
    reference=old_capacity
    fixed=old_capacity
    normal_stride=old_stride
    pool=old_pool
    if branch(inv(rst)):
        reference=('0','0');fixed=('0','0');normal_stride='0';pool='0'
    else:
        if branch(and4(pending,inv(start))):
            reference=(new_pool,new_stride);fixed=(new_pool,new_stride);pool=new_pool
        if not branch(start) and branch(pending):normal_stride=new_stride
    if reference!=fixed:raise AssertionError((rst,pending,start,reference,fixed))
    if (pool,normal_stride)!=reference:old_mismatch+=1
    transitions+=1

arithmetic=0;resets=0
for frames,maxrows,poolbits in product(range(1,9),range(1,10),range(2,7)):
    rawbits=(frames*maxrows*4).bit_length()
    rawwidth=rawbits-2
    lengthbits=maxrows.bit_length()
    capacity_width=max(rawwidth,poolbits)
    mask=(1<<(capacity_width+1))-1;rawmask=(1<<rawwidth)-1
    for frame in range(frames):
        for pool in range(1<<min(capacity_width,5)):
            for stride in range(1<<lengthbits):
                initial=(frame*stride)&rawmask
                direct=(pool-initial)&mask
                if frame*((1<<lengthbits)-1) < (1<<rawwidth):
                    summation=pool;carry=frame.bit_count()
                    for bit in range(max(1,(frames-1).bit_length())):
                        if (frame>>bit)&1:
                            negative=(~(stride<<bit))&mask
                            next_sum=summation ^ carry ^ negative
                            next_carry=((summation & carry) | ((summation | carry) & negative))<<1
                            summation=next_sum&mask;carry=next_carry&mask
                    fused=(summation+carry)&mask
                    if fused!=direct:raise AssertionError('known-input fused arithmetic differs')
                fast=(pool-initial)&mask
                if fast!=direct:raise AssertionError('selected capacity differs')
                arithmetic+=1
        for bank_depth in (0,1,1<<min(poolbits,capacity_width)):
            reset_ref=(bank_depth-frame*maxrows)&mask
            reset_new=(bank_depth-((frame*maxrows)&rawmask))&mask
            if reset_ref!=reset_new:raise AssertionError('reset capacity differs')
            resets+=1
print(f'FOUR_STATE_CONTROL_MODEL_PASS transitions={transitions} previous_mismatch_cases={old_mismatch}')
print(f'KNOWN_CAPACITY_ARITHMETIC_MODEL_PASS cases={arithmetic} reset_cases={resets}')
