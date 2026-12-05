#!/usr/bin/env python3
"""Arrange selected module connections for readable document display."""
from generate_frontend_flows import Chart


def two_paths(name, first, second):
    c=Chart(name, 1150)
    for prefix, y, labels in (('a',20,first),('b',570,second)):
        for step,dy,text in zip(('in','module','out'),(0,150,300),labels):
            c.shape(prefix+step,text,310,y+dy,460,90,'action' if step=='module' else 'end')
        c.down(prefix+'in',prefix+'module');c.down(prefix+'module',prefix+'out')
    c.write(name)


def admission():
    c=Chart('descriptor-admission',800)
    c.shape('static','u_static_ready\nconv_descriptor_static_ready',40,20,420,85)
    c.shape('phase','u_phase_context\nconv_descriptor_phase_context',620,20,420,85)
    c.shape('admit','u_admission\nconv_descriptor_run_admission',325,250,430,85)
    c.shape('out','o_ready / o_commit',325,450,430,85,'end')
    c.edge('static_admit','static','admit',style='exitX=0.5;exitY=1;entryX=0;entryY=0.5;',points=[(250,292)])
    c.edge('phase_admit','phase','admit',style='exitX=0.5;exitY=1;entryX=1;entryY=0.5;',points=[(830,292)])
    c.down('admit','out');c.write('descriptor-admission')


def tile_path():
    c=Chart('tile-path',800)
    c.shape('decode','conv_ia_tile_path\n地址解码与分块控制',310,20,460,85)
    c.shape('front','u_front\nconv_im2col_frontend',310,240,460,85)
    c.shape('write','u_write\nconv_ia_write_adapter',310,460,460,85)
    c.down('decode','front','tile_*');c.down('front','write','wr_*');c.write('tile-path')


if __name__=='__main__':
    admission();tile_path()
    two_paths('descriptor-bounds',
        ('空间起点、行数和累加范围','u_extent\nconv_descriptor_extent','o_tile_rows_in_range\no_tile_q_before_end'),
        ('组通道、起始通道、列数\n和高段关系','g_incoming_group_range.u_fits\nconv_descriptor_group_fits','o_group_fits'))
    two_paths('descriptor-read-state',
        ('prepared_offset_q\nprepared_bytes_q','u_word_span\nconv_descriptor_word_span','prepared_word_fits'),
        ('i_request_tag\nprevious_tag_q','u_request_match\nconv_descriptor_match','tag_equal'))
    two_paths('im2col-geometry',
        ('bound_a / bound_b','g_coordinate_bound[].g_evaluate\n.u_step: conv_coordinate_step','o_bound_sum'),
        ('i_group_base_addr\nchannel_byte_offset','u_channel_address\nconv_full_address_add','o_channel_addr'))
