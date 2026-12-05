#!/usr/bin/env python3
"""Generate and execute a continuous real-NPU GEMM and convolution example."""
import csv
import hashlib
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
OUT = ROOT / 'build/timing_examples/long_compute'
HERE = Path(__file__).resolve().parent
PROFILE = ROOT / 'perf_lab/current_design_comparison_20261128/current_npu/work/sim/build.json'


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def make_inputs():
    """Independent integer dot products, including ties-to-even quantization."""
    params = []
    for job in (1, 2):
        cfg = [0] * 64
        cfg[0:12] = [0x4e505531, 16, 4, 16, 16 if job == 1 else 9,
                     16 if job == 1 else 4, 1, 1, 0, 16, 131072, 131072]
        cfg[12] = int(job == 2)
        cfg[14:21] = [0x10000, 0x20000, 0x30000, 0x40000,
                      16 if job == 1 else 64, cfg[4], cfg[5]]
        cfg[24:28] = [0x40000000, 0xfffffffc, 0xffffff80, 127]
        cfg[30:32] = [0x10001, 0x10001]
        cfg[61:63] = [1, 2]
        if job == 2:
            cfg[32:49] = [1, 0x10000, 4, 4, 1, 1, 0, 3, 3, 4, 4, 1, 1, 1, 1, 1, 1]
        mem = bytearray(bytes.fromhex('c33ca55a') * 131072)
        a = [(i * 7 + 3) % 13 - 6 for i in range(256 if job == 1 else 16)]
        b = [(i * 5 + 1) % 11 - 5 for i in range(cfg[4] * cfg[5])]
        bias = [i * 3 - 9 for i in range(cfg[5])]
        mem[0x10000:0x10000+len(a)] = bytes(x & 255 for x in a)
        mem[0x20000:0x20000+len(b)] = bytes(x & 255 for x in b)
        for i, x in enumerate(bias):
            mem[0x30000+4*i:0x30004+4*i] = x.to_bytes(4, 'little', signed=True)
        outputs = []
        for p in range(16):
            for oc in range(cfg[5]):
                acc = bias[oc]
                for q in range(cfg[4]):
                    if job == 1:
                        x = a[p*16+q]
                    else:
                        y, xcoord = p//4 + q//3 - 1, p%4 + q%3 - 1
                        x = a[y*4+xcoord] if 0 <= y < 4 and 0 <= xcoord < 4 else 0
                    acc += x * b[oc*cfg[4]+q]
                quotient, remainder = divmod(acc, 32)
                quant = quotient + int(remainder > 16 or (remainder == 16 and quotient % 2))
                outputs.append(max(-128, min(127, quant)) & 255)
        golden = bytearray(mem)
        golden[0x40000:0x40000+len(outputs)] = bytes(outputs)
        (OUT / f'job{job}_config.mem').write_text(''.join(f'{v:08x}\n' for v in cfg))
        for name, data in [('init', mem), ('golden', golden)]:
            (OUT / f'job{job}_{name}.mem').write_text(''.join(
                f'{int.from_bytes(data[i:i+4], "little"):08x}\n' for i in range(0, len(data), 4)))
        params.append(dict(job=job, operator='GEMM' if job == 1 else 'Conv2D',
                           output_rows=16, output_channels=cfg[5], reduction=cfg[4],
                           output_bytes=len(outputs), quantization='clip(RNE(accumulator/32),-128,127)',
                           image=None if job == 1 else dict(h=4,w=4,c=1,kernel=3,pad=1,stride=1),
                           config_words=cfg))
    return params


# name, expression, width, radix, validity condition
SIGNALS = [
    ('job', 'job', 32, 'decimal', 'always'),
    ('clk', 'clk', 1, 'decimal', 'always'), ('rst_n', 'rst_n', 1, 'decimal', 'always'),
    ('start', 'calc_start', 1, 'decimal', 'rst_n'),
    ('ready', 'sa_ready', 1, 'decimal', 'rst_n'),
    ('done', 'done_valid', 1, 'decimal', 'rst_n'),
    ('done_ready', 'done_ready', 1, 'decimal', 'rst_n'),
    ('err', 'err_code', 2, 'decimal', 'done'),
    ('conv', 'u_dut.cfg_conv_enable', 1, 'decimal', 'start && ready'),
    ('rows', 'u_dut.k', 32, 'decimal', 'start && ready'),
    ('reduction', 'u_dut.n', 32, 'decimal', 'start && ready'),
    ('columns', 'u_dut.m', 32, 'decimal', 'start && ready'),
    ('cfg_valid', 'u_dut.cfg_valid_q', 3, 'hex', 'rst_n'),
    ('cfg_fire', 'u_dut.cfg_stage2_fire', 1, 'decimal', 'rst_n'),
    ('ia_start', 'u_dut.ia_dma_start', 1, 'decimal', 'rst_n'),
    ('ia_busy', 'u_dut.ia_dma_busy', 1, 'decimal', 'rst_n'),
    ('ia_write', 'u_dut.ia_dma_wr_valid[0]', 1, 'decimal', 'rst_n'),
    ('ia_data', 'u_dut.ia_dma_wr_data[0]', 16, 'hex', 'ia_write'),
    ('ia_row', 'u_dut.u_matrix_engine.ia_row_valid', 1, 'decimal', 'rst_n'),
    ('ia_lane0', 'u_dut.u_matrix_engine.u_compute_core.ia_vec_in[0]', 16, 'hex', 'ia_row'),
    ('weight_commit', 'u_dut.u_matrix_engine.u_compute_core.weight_commit', 1, 'decimal', 'rst_n'),
    ('acc_valid', 'u_dut.u_matrix_engine.acc_data_valid', 1, 'decimal', 'rst_n'),
    ('acc_lane0', 'u_dut.u_matrix_engine.u_compute_core.acc_data_out[0]', 32, 'hex', 'acc_valid'),
    ('quant_start', 'u_dut.u_matrix_engine.requant_group_start', 1, 'decimal', 'rst_n'),
    ('quant_valid', 'u_dut.u_matrix_engine.u_output_pipeline.requant_out_valid', 1, 'decimal', 'rst_n'),
    ('quant_lane0', 'u_dut.requant_out[0]', 8, 'hex', 'quant_valid'),
    ('oa_start', 'u_dut.oa_dma_start', 1, 'decimal', 'rst_n'),
    ('oa_valid', 'u_dut.oa_dma_src_wvalid', 1, 'decimal', 'rst_n'),
    ('dma_idle', 'u_dut.dma_idle', 1, 'decimal', 'rst_n'),
]
for channel, fields in [('ar', [('valid',1),('ready',1),('addr',32),('len',8),('size',3),('burst',2)]),
                        ('r', [('valid',1),('ready',1),('data',64),('resp',2),('last',1)]),
                        ('aw', [('valid',1),('ready',1),('addr',32),('len',8),('size',3),('burst',2)]),
                        ('w', [('valid',1),('ready',1),('data',64),('strb',8),('last',1)]),
                        ('b', [('valid',1),('ready',1),('resp',2)])]:
    for field, width in fields:
        name = channel + field
        SIGNALS.append((name, name, width, 'hex' if field in ('addr','data','strb') else 'decimal',
                        'rst_n' if field in ('valid','ready') else channel+'valid'))


def generate():
    base = (ROOT / 'perf_lab/current_design_comparison_20261128/current_npu/work/sim/tb_latest_operators.sv').read_text()
    base = base[:base.index('    assign hits=')]
    base = base.replace('tb_latest_operators', 'tb_long_compute').replace('524288', '131072')
    base = base.replace('always @(posedge clk) if (rst_n) cycle <= cycle + 1;', '')
    memory_instance = '''
    conv_test_axi_memory #(.WORDS(WORDS),.BUS_WIDTH(64),.READ_FIRST_LATENCY(8)) u_mem (
      .clk,.rst_n,.new_job,.protect_input(1'b0),.inject_error(1'b0),.error_injected,
      .input_lo(cfg[33]),.input_hi(cfg[33]+cfg[34]*cfg[35]*cfg[36]),.other_lo,.other_hi,
      .read_bytes,.input_read_bytes,.read_requests,.write_bytes,
      .arvalid,.arready,.araddr,.arlen,.arsize,.arburst,.rvalid,.rready,.rdata,.rresp,.rlast,
      .awvalid,.awready,.awaddr,.awlen,.awsize,.awburst,.wvalid,.wready,.wdata,.wstrb,.wlast,
      .bvalid,.bready,.bresp);
'''
    columns = 'cycle,phase,' + ','.join(s[0] for s in SIGNALS)
    fmt = '%0d,%s,' + ','.join('%h' if s[3] == 'hex' else '%0d' for s in SIGNALS) + '\\n'
    sampler = '\n    task automatic sample(input string phase);\n        $fwrite(trace_fd,"' + fmt + '",cycle,phase,\n            ' + ','.join(s[1] for s in SIGNALS) + ');\n    endtask\n'
    sampler += '    initial begin\n        trace_fd=$fopen("trace.csv","w");\n        $fwrite(trace_fd,"' + columns + '\\n");\n        forever begin #4; sample("pre"); #2; sample("post"); #4; cycle=cycle+1; end\n    end\n'
    (OUT / 'tb_long_compute.sv').write_text(base + memory_instance +
        (HERE / 'scenario.svh').read_text() + sampler + '\nendmodule\n')
    # Response registers retain rising-edge accounting; the external slave
    # drives its ready and response ports only on falling edges.
    memory = (ROOT / 'verif/conv/npu/axi_memory.sv').read_text()
    declarations = '''
    logic rvalid_q=0,rlast_q=0,bvalid_q=0;
    logic [BUS_WIDTH-1:0] rdata_q=0;
    logic [1:0] rresp_q=0,bresp_q=0;
    always @(negedge clk) begin
        rvalid=rvalid_q; rlast=rlast_q; rdata=rdata_q; rresp=rresp_q;
        bvalid=bvalid_q; bresp=bresp_q;
    end
'''
    memory = re.sub(r'\b(rvalid|rlast|rdata|rresp|bvalid|bresp)\s*<=', r'\1_q<=', memory)
    memory = re.sub(r'assign (arready|awready|wready)=(.*?);',
                    r'always @(negedge clk) \1=\2;', memory)
    memory = memory.replace('    localparam int BUS_BYTES', declarations + '\n    localparam int BUS_BYTES')
    (OUT / 'axi_memory.sv').write_text(memory)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    params = make_inputs()
    generate()
    profile = json.loads(PROFILE.read_text())
    cmd = profile['command'][:]
    cmd[0] = '/usr/local/bin/verilator'
    cmd = [x.replace('tb_latest_operators', 'tb_long_compute') for x in cmd]
    cmd[cmd.index('--Mdir')+1] = str(OUT / 'obj')
    cmd[cmd.index('-j')+1] = '4'
    for i, arg in enumerate(cmd):
        if arg.endswith('/tb_long_compute.sv'):
            cmd[i] = str(OUT / 'tb_long_compute.sv')
        if arg.endswith('/axi_memory.sv'):
            cmd[i] = str(OUT / 'axi_memory.sv')
    # Current enabled Verilator determines its own supported compiler flags.
    if '--output-groups' in cmd:
        i=cmd.index('--output-groups'); del cmd[i:i+2]
    sources = [x for x in cmd if Path(x).is_file()]
    sources += [str(HERE/'run.py'),str(HERE/'scenario.svh'),str(PROFILE),
                str(ROOT/'perf_lab/current_design_comparison_20261128/current_npu/work/sim/tb_latest_operators.sv'),
                str(ROOT/'verif/conv/npu/axi_memory.sv')]
    before = {x: sha(x) for x in sources}
    state = dict(command=cmd, source_sha256=before, parameters=params,
                 git_head=subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip(),
                 tool_version=subprocess.check_output([cmd[0],'--version'],text=True).strip())
    state['rtl_matches_current_verified_snapshot'] = all(
        sha(path)==digest for path,digest in profile['source_sha256'].items()
        if '/rtl/' in path and Path(path).is_file())
    assert state['rtl_matches_current_verified_snapshot']
    (OUT / 'execution.json').write_text(json.dumps(state,indent=2)+'\n')
    with (OUT / 'build.log').open('w') as log:
        status = subprocess.run(cmd,cwd=OUT,stdout=log,stderr=subprocess.STDOUT).returncode
    state['build_returncode'] = status
    if status == 0:
        run = [str(OUT/'obj/Vtb_long_compute')]
        state['run_command'] = run
        with (OUT / 'run.log').open('w') as log:
            state['run_returncode'] = subprocess.run(run,cwd=OUT,stdout=log,stderr=subprocess.STDOUT).returncode
    state['sources_unchanged'] = before == {x:sha(x) for x in sources}
    (OUT/'execution.json').write_text(json.dumps(state,indent=2)+'\n')
    if status or state.get('run_returncode'):
        raise SystemExit(status or state['run_returncode'])
    summarize(state)


def summarize(state):
    rows=list(csv.DictReader((OUT/'trace.csv').open()))
    assert len(rows)%2 == 0
    for c in range(len(rows)//2):
        assert rows[2*c]['cycle'] == rows[2*c+1]['cycle'] == str(c)
        assert [rows[2*c]['phase'],rows[2*c+1]['phase']] == ['pre','post']
        assert rows[2*c]['clk']=='0' and rows[2*c+1]['clk']=='1'
    stimulus=['rst_n','start','done_ready','conv','rows','reduction','columns',
              'arready','rvalid','rdata','rresp','rlast','awready','wready','bvalid','bresp']
    for pre,post in zip(rows[::2],rows[1::2]):
        for col in stimulus:
            assert pre[col]==post[col], (pre['cycle'],col,'input changed around rising edge')
    stalled_checks=0
    pre_rows=rows[::2]
    fields={'ar':['araddr','arlen','arsize','arburst'],
            'r':['rdata','rresp','rlast'],'aw':['awaddr','awlen','awsize','awburst'],
            'w':['wdata','wstrb','wlast'],'b':['bresp']}
    per_job=[]
    for job in (1,2):
        pending_read=[]; pending_write=[]; pending_b=0
        counts={ch:0 for ch in fields}
        stalls={ch:0 for ch in fields}
        total_write_bytes=0
        for i,row in enumerate(pre_rows):
            if int(row['job']) != job or row['rst_n'] != '1':
                continue
            for ch,payload in fields.items():
                if row[ch+'valid']=='1' and row[ch+'ready']=='0':
                    stalls[ch]+=1
                    following=pre_rows[i+1]
                    assert following[ch+'valid']=='1'
                    assert all(following[f]==row[f] for f in payload)
                    stalled_checks+=1
                if row[ch+'valid']=='1' and row[ch+'ready']=='1':
                    counts[ch]+=1
                    if ch=='ar': pending_read.append(int(row['arlen'])+1)
                    elif ch=='r':
                        assert pending_read
                        pending_read[0]-=1
                        assert (row['rlast']=='1') == (pending_read[0]==0)
                        if pending_read[0]==0: pending_read.pop(0)
                    elif ch=='aw': pending_write.append(int(row['awlen'])+1)
                    elif ch=='w':
                        assert pending_write
                        pending_write[0]-=1
                        assert (row['wlast']=='1') == (pending_write[0]==0)
                        total_write_bytes+=int(row['wstrb'],16).bit_count()
                        if pending_write[0]==0:
                            pending_write.pop(0); pending_b+=1
                    elif ch=='b':
                        assert pending_b>0
                        pending_b-=1
            if row['done']=='1':
                assert not pending_read and not pending_write and pending_b==0
                assert row['dma_idle']=='1'
        assert not pending_read and not pending_write and pending_b==0
        assert counts['ar'] and counts['r'] and counts['aw']==counts['b'] and counts['w']
        per_job.append(dict(job=job,handshakes=counts,wait_cycles=stalls,
                            written_bytes=total_write_bytes,checked_memory_words=131072,
                            output_bytes=state['parameters'][job-1]['output_bytes']))
    events=[]
    for row in rows[::2]:
        active=[]
        for channel in ('ar','r','aw','w','b'):
            if row[channel+'valid']=='1' and row[channel+'ready']=='1': active.append(channel+'_handshake')
        for signal in ('cfg_fire','ia_start','ia_row','acc_valid','quant_start','quant_valid','oa_start'):
            if row[signal]=='1': active.append(signal)
        if row['start']=='1' and row['ready']=='1': active.append('start_accept')
        if row['done']=='1' and row['done_ready']=='1': active.append('done_accept')
        if active: events.append(dict(cycle=int(row['cycle']),job=int(row['job']),events=active))
    for pre,post in zip(rows[::2],rows[1::2]):
        if pre['done']=='0' and post['done']=='1':
            events.append(dict(cycle=int(pre['cycle']),job=int(pre['job']),events=['done_assert_post']))
    events.sort(key=lambda event:event['cycle'])
    jobs=[]; windows=[]
    for job in (1,2):
        je=[e for e in events if e['job']==job]
        selected={name:[e['cycle'] for e in je if name in e['events']] for name in
                  ('start_accept','cfg_fire','ar_handshake','r_handshake','ia_row','acc_valid','quant_start','quant_valid','aw_handshake','w_handshake','b_handshake','done_assert_post','done_accept')}
        assert len(selected['start_accept'])==len(selected['done_accept'])==1
        assert selected['b_handshake'][-1] < selected['done_accept'][0]
        jobs.append(dict(job=job,events=selected,
                         completion_latency_cycles=selected['done_assert_post'][0]-selected['start_accept'][0],
                         acceptance_latency_cycles=selected['done_accept'][0]-selected['start_accept'][0]))
        for stage, signal in [('configuration','start_accept'),('read','ar_handshake'),('read-return','r_handshake'),('array','ia_row'),('quantization','quant_valid'),('write','aw_handshake'),('completion','done_assert_post')]:
            center=selected[signal][0]
            windows.append(dict(job=job,stage=stage,start_cycle=max(0,center-3),end_cycle=min(len(rows)//2-1,center+6)))
    contract=dict(csv=str(OUT/'trace.csv'),sampling=dict(period_ns=10,pre='rising edge minus 1 ns; clk=0; handshake values',post='rising edge plus 1 ns; clk=1; NBA and combinational settling complete',external_drive='falling edge',cycle_zero_rising_edge_ns=5),
                  parameters=state['parameters'],columns={s[0]:dict(name=s[1] if s[1].startswith('u_dut.') or s[0] in ('job','clk','rst_n') else 'u_dut.'+('m_axi_'+s[1] if s[0].startswith(('ar','aw','rdata','rvalid','rready','rresp','rlast','wvalid','wready','wdata','wstrb','wlast','bvalid','bready','bresp')) else s[1]),width=s[2],format=s[3],valid_qualifier=s[4]) for s in SIGNALS},
                  cycle_count=len(rows)//2,row_count=len(rows),events=events,jobs=jobs,suggested_windows=windows)
    contract['columns']['cycle']=dict(name='testbench cycle index',width=64,format='decimal',valid_qualifier='always')
    contract['columns']['phase']=dict(name='testbench sampling phase',width=None,format='pre/post',valid_qualifier='always')
    (OUT/'trace_analysis.json').write_text(json.dumps(contract,indent=2)+'\n')
    groups = {
        'configuration': ['rst_n','start','ready','conv','rows','reduction','columns','cfg_valid','cfg_fire'],
        'read': ['arvalid','arready','araddr','arlen','rvalid','rready','rdata','rlast','ia_start','ia_write','ia_data'],
        'array': ['ia_row','ia_lane0','weight_commit','acc_valid','acc_lane0','ia_busy'],
        'quantization': ['acc_valid','acc_lane0','quant_start','quant_valid','quant_lane0','oa_valid'],
        'write': ['oa_valid','awvalid','awready','awaddr','awlen','wvalid','wready','wdata','wstrb','wlast','bvalid','bready'],
        'completion': ['bvalid','bready','dma_idle','done','done_ready','err','ready','start'],
    }
    groups['read-return']=['rvalid','rready','rdata','rresp','rlast','ia_write','ia_data','ia_busy']
    aliases={'start':'calc_start','ready':'sa_ready','done':'done_valid','err':'err_code'}
    signals=[]
    for col, expression, width, radix, qualifier in SIGNALS:
        if col == 'job':
            continue
        if expression.startswith('u_dut.'):
            name=expression[len('u_dut.'):]
        elif col in ('clk','rst_n','done_ready'):
            name=col
        elif col in aliases:
            name=aliases[col]
        else:
            name='m_axi_'+expression
        signals.append(dict(column=col,name=name,width=width,radix=16 if radix=='hex' else 10,
                            valid=qualifier if qualifier not in ('always','rst_n','start && ready') else None,
                            group=next((g for g,cols in groups.items() if col in cols),'configuration')))
    views=[dict(id=f"job{v['job']}-{v['stage']}",title=f"Job {v['job']}: {v['stage']}",
                start=v['start_cycle'],end=v['end_cycle'],columns=['clk']+groups[v['stage']]) for v in windows]
    official=dict(version=1,cases=[dict(id='npu-gemm-conv',title='Continuous GEMM and Conv2D',
        csv=str((OUT/'trace.csv').relative_to(ROOT)),clock_period_ns=10,
        parameters=dict(SIZE=16,BUS_WIDTH=64,SHARED_BANK_BYTES=4096,SHARED_BANK_COUNT=9,
                        CONV_LINE_BYTES=128,CONV_CACHE_SETS=256,CONV_CACHE_WAYS=2,jobs=state['parameters']),
        signals=signals,events=[dict(cycle=e['cycle'],name=f"job{e['job']} {name}") for e in events for name in e['events']],views=views)])
    (OUT/'trace_contract.json').write_text(json.dumps(official,indent=2)+'\n')
    (OUT/'validation.json').write_text(json.dumps(dict(passed=True,
        cycle_count=len(rows)//2,csv_rows=len(rows),pre_post_pairs=len(rows)//2,
        external_input_stability_checks=len(rows)//2*len(stimulus),
        stalled_payload_checks=stalled_checks,jobs=per_job,
        done_handshakes=2,done_rises=2,rtl_matches_current_verified_snapshot=state.get('rtl_matches_current_verified_snapshot'),
        source_sha256_unchanged=state['sources_unchanged']),indent=2)+'\n')
    print(json.dumps(dict(cycles=contract['cycle_count'],rows=len(rows),jobs=jobs),indent=2))


if __name__ == '__main__':
    main()
