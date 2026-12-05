#!/usr/bin/env python3
"""Create editable diagrams for convolution descriptor and geometry details."""
from generate_frontend_flows import Chart


def address_example():
    c = Chart('coordinate_example', 1000)
    c.shape('p','输出位置 p=3',70,20,260,55,'end')
    c.shape('q','累加位置 q=5',750,20,260,55,'end')
    c.shape('decode_p','分解输出位置',70,130,260,55)
    c.shape('decode_q','分解累加位置',750,130,260,55)
    c.shape('out','(oy, ox) = (1, 1)',70,240,260,55,'end')
    c.shape('kernel','(ky, kx, ch) = (1, 0, 1)',750,240,260,55,'end')
    c.shape('coord','计算输入坐标',410,400,260,55)
    c.shape('xy','(iy, ix) = (2, 1)',410,510,260,55,'end')
    c.shape('address','计算字节地址',410,620,260,55)
    c.shape('answer','input_base + 15',410,730,260,55,'end')
    for a,b in [('p','decode_p'),('decode_p','out'),('q','decode_q'),('decode_q','kernel'),('coord','xy'),('xy','address'),('address','answer')]: c.down(a,b)
    c.edge('out_coord','out','coord',style='exitX=0.5;exitY=1;entryX=0;entryY=0.5;',points=[(200,427)])
    c.edge('kernel_coord','kernel','coord',style='exitX=0.5;exitY=1;entryX=1;entryY=0.5;',points=[(880,427)])
    c.edge('channel_address','kernel','address','ch',style='exitX=1;exitY=0.5;entryX=1;entryY=0.5;',points=[(1060,267),(1060,647)])
    c.write('coordinate-example-flow')


def descriptor_choice():
    c = Chart('descriptor_commit_choice', 920)
    c.shape('assemble','组装准备字段',420,20,240,55,'end')
    c.shape('register','使用寄存路径？',450,145,180,100,'decision')
    c.shape('mode','p_register_descriptor',25,80,345,45,'note')
    c.shape('direct','使用当前字段',70,167,250,55)
    c.shape('stored','保存准备字段',760,167,250,55)
    c.shape('sel','u_commit 选择字段',410,405,260,55)
    c.shape('out','输出提交描述符',410,535,260,55,'end')
    c.down('assemble','register');c.left('register','direct','否');c.right('register','stored','是')
    c.edge('direct_sel','direct','sel',style='exitX=0.5;exitY=1;entryX=0;entryY=0.5;',points=[(195,432)])
    c.edge('stored_sel','stored','sel',style='exitX=0.5;exitY=1;entryX=1;entryY=0.5;',points=[(885,432)])
    c.down('sel','out');c.write('descriptor-selection-flow')


def wrap_update():
    c=Chart('wrap_register_update', 1050)
    c.shape('reset','复位有效？',450,25,180,100,'decision')
    c.shape('reset_note','!rst_n',50,40,300,60,'note')
    c.shape('clear','清零三个回绕位',760,47,240,55,'end')
    c.shape('start','准备回绕候选',420,205,240,55)
    c.shape('choose','选择写入位和值',420,320,240,55)
    c.shape('component','u_wrap_update',40,317,300,60,'note')
    c.shape('permit','允许更新该位？',450,455,180,100,'decision')
    c.shape('signal','wrap_write',50,470,300,60,'note')
    c.shape('update','保存选择值',760,477,230,55,'end')
    c.shape('hold','保持原有值',420,695,240,55,'end')
    c.right('reset','clear','是');c.down('reset','start','否');c.down('start','choose');c.down('choose','permit');c.right('permit','update','是');c.down('permit','hold','否');c.write('wrap-update-flow')


def format_sample():
    c=Chart('sample_formatting', 1040)
    c.shape('word','选择数据字',420,20,240,55,'end')
    c.shape('shift','按字节偏移右移',420,130,240,55)
    c.shape('allow','通道允许输出？',450,245,180,100,'decision')
    c.shape('allow_note','i_stream_context && i_mask[lane]',30,260,370,60,'note')
    c.shape('zero','输出零值',760,267,240,55,'end')
    c.shape('s16','输入为 INT16？',450,440,180,100,'decision')
    c.shape('is16','提取 16 位样本',760,462,240,55)
    c.shape('is8','提取 8 位并加偏移',70,462,250,55)
    c.shape('out','输出有符号样本',420,700,240,55,'end')
    c.down('word','shift');c.down('shift','allow');c.right('allow','zero','否');c.down('allow','s16','是');c.right('s16','is16','是');c.left('s16','is8','否')
    c.edge('s8_out','is8','out',style='exitX=0.5;exitY=1;entryX=0;entryY=0.5;',points=[(195,727)])
    c.edge('s16_out','is16','out',style='exitX=0.5;exitY=1;entryX=1;entryY=0.5;',points=[(880,727)])
    c.write('sample-format-flow')


def epoch_sum():
    c=Chart('channel_sum', 1000)
    c.shape('input','接收通道及偏移',420,20,240,55,'end')
    c.shape('low','计算低位和进位',65,170,260,55)
    c.shape('high','计算高位候选值',755,170,260,55)
    c.shape('step','选择步长结果',65,325,260,55)
    c.shape('choice','i_selected',250,390,150,50,'note')
    c.shape('select','按进位选择高位',420,500,240,55)
    c.shape('output','组合 18 位结果',420,665,240,55,'end')
    c.edge('input_low','input','low',style='exitX=0.25;exitY=1;entryX=0.5;entryY=0;',points=[(480,115),(195,115)])
    c.edge('input_high','input','high',style='exitX=0.75;exitY=1;entryX=0.5;entryY=0;',points=[(600,115),(885,115)])
    c.down('low','step')
    c.edge('step_select','step','select',style='exitX=0.5;exitY=1;entryX=0;entryY=0.5;',points=[(195,527)])
    c.edge('high_select','high','select',style='exitX=0.5;exitY=1;entryX=1;entryY=0.5;',points=[(885,527)])
    c.edge('step_output','step','output',style='exitX=0;exitY=0.5;entryX=0;entryY=0.5;',points=[(20,352),(20,692)])
    c.down('select','output');c.write('channel-sum-flow')


if __name__=='__main__':
    address_example();descriptor_choice();wrap_update();format_sample();epoch_sum()
