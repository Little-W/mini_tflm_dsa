#!/usr/bin/env python3
"""Check convolution, Add, pooling and dense references using NumPy integer math.

Weights are decoded from the TFLite file. Input tensors and Q31 coefficients
come from the prepared manifest. This checker has no production C or RTL
arithmetic dependency for NumPy operators. Softmax uses a separately built TFLM reference.
"""
from __future__ import annotations
import argparse
import importlib.util
import hashlib
import math
import json
from pathlib import Path
import sys
sys.dont_write_bytecode=True
import numpy as np

ROOT=Path(__file__).resolve().parents[3]
sys.path[:0]=[str(ROOT/'verif/tflm/model_benchmark/support'),str(ROOT/'veri/sim')]
from build_paths import resolve_build_directory
from model_data import MODELS, validate_model

_TOOLS_SPEC=importlib.util.spec_from_file_location('integer_graph_model_tools',ROOT/'verif/conv/models/extract_shapes.py')
_TOOLS=importlib.util.module_from_spec(_TOOLS_SPEC)
_TOOLS_SPEC.loader.exec_module(_TOOLS)


def _softmax_reference(parent=None,compiler='g++',*,readonly=()):
    spec=importlib.util.spec_from_file_location('integer_graph_softmax_backend',
        Path(__file__).with_name('softmax_reference.py'))
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    return module.SoftmaxReference(parent,compiler,readonly=readonly)


def rne(value,denominator):
    q=np.floor_divide(value,denominator)
    r=value-q*denominator
    return q+((r>denominator-r)|((r==denominator-r)&((q&1)!=0)))

def requant(value,parameters):
    value=np.asarray(value,dtype=np.int64)
    if np.any(value<-(1<<31)) or np.any(value>(1<<31)-1):
        raise ValueError('Accumulator exceeds the supported INT32 range')
    mult=np.array(parameters['multipliers'],dtype=np.int64)
    shift=np.array(parameters['shifts'],dtype=np.int64)
    return rne(value*mult,np.left_shift(np.int64(1),31-shift))

def limits(tensor,activation):
    q=tensor['quantization'];zp=q['zero_points'][0];scale=q['scales'][0]
    if activation not in ('NONE','RELU','RELU6','RELU_N1_TO_1'):
        raise ValueError('Unsupported activation '+activation)
    return _TOOLS.activation_bounds(activation,scale,zp,np)

def load_schema(root=None):
    root=Path(root).resolve() if root is not None else ROOT
    path=root/'drivers/tflm/tflm/tflite-micro/tensorflow/lite/python/schema_py_generated.py'
    spec=importlib.util.spec_from_file_location('benchmark_schema',path)
    schema=importlib.util.module_from_spec(spec);spec.loader.exec_module(schema)
    return schema

def _payload(directory,record):
    path=(directory/record['path']).resolve()
    if not path.is_relative_to(directory):
        raise ValueError('Prepared payload leaves its input directory')
    raw=path.read_bytes()
    if len(raw)!=record['bytes'] or hashlib.sha256(raw).hexdigest()!=record['sha256']:
        raise ValueError('Prepared payload length or SHA256 differs: '+str(path))
    return raw


def _validate_shape_signature(shape,signature):
    if not shape or any(d<=0 for d in shape):
        raise ValueError('Concrete tensor dimensions must be positive')
    if signature and (len(signature)!=len(shape) or
            any(bound!=-1 and bound!=dimension for bound,dimension in zip(signature,shape))):
        raise ValueError('Tensor shape signature does not match its concrete shape')


def rebuild_graph(schema,model):
    """Read the complete supported static graph through the project TFLite parser."""
    if model.Version()!=3 or model.SubgraphsLength()!=1:
        raise ValueError('Only single-subgraph TFLite version 3 models are supported')
    graph=model.Subgraphs(0)
    vector=_TOOLS.vector
    inputs=vector(graph,'Inputs',int);outputs=vector(graph,'Outputs',int)
    if len(inputs)!=1 or len(outputs)!=1:
        raise ValueError('Only one graph input and output are supported')
    types=_TOOLS.enum_names(schema.TensorType);builtins=_TOOLS.enum_names(schema.BuiltinOperator)
    tensors=[]
    for index in range(graph.TensorsLength()):
        tensor=graph.Tensors(index)
        item=_TOOLS.tensor_summary(model,graph,index,types)
        dtype=item['dtype'].lower();shape=item['shape'];q=item['quantization']
        if dtype not in ('int8','int32') or not shape or any(d<=0 for d in shape):
            raise ValueError('Unsupported tensor type or shape')
        if tensor.IsVariable() or tensor.Sparsity() is not None or tensor.VariantTensorsLength():
            raise ValueError('Variable, sparse and variant tensors are unsupported')
        signature=vector(tensor,'ShapeSignature',int)
        _validate_shape_signature(shape,signature)
        quant=tensor.Quantization()
        if quant is not None and (quant.DetailsType()!=0 or quant.MinLength() or quant.MaxLength()):
            raise ValueError('Unsupported extended tensor quantization')
        if (len(q['scale'])!=len(q['zero_point']) or
                any(not math.isfinite(scale) or scale<=0 for scale in q['scale'])):
            raise ValueError('Invalid tensor quantization')
        low,high=(-128,127) if dtype=='int8' else (-(1<<31),(1<<31)-1)
        if any(point<low or point>high for point in q['zero_point']):
            raise ValueError('Tensor zero point exceeds its integer type')
        buffer=model.Buffers(tensor.Buffer())
        if hasattr(buffer,'Offset') and (buffer.Offset() or buffer.Size()):
            raise ValueError('External constant buffers are unsupported')
        if item['constant_bytes'] and item['constant_bytes']!=math.prod(shape)*np.dtype(dtype).itemsize:
            raise ValueError('Constant size differs from its tensor shape')
        if dtype=='int8' and (not item['constant_bytes'] or index in inputs+outputs) and len(q['scale'])!=1:
            raise ValueError('Only per-tensor INT8 activation quantization is supported')
        quantization={'scales':q['scale'],'zero_points':q['zero_point'],'quantized_dimension':q['quantized_dimension']}
        tensors.append({'index':index,'name':item['name'],'shape':shape,'dtype':dtype,
            'constant_bytes':item['constant_bytes'],**quantization,'quantization':quantization.copy()})
    if any(index<0 or index>=len(tensors) for index in inputs+outputs):
        raise ValueError('Invalid graph input or output tensor')
    if any(tensors[index]['dtype']!='int8' for index in inputs+outputs):
        raise ValueError('Only INT8 graph inputs and outputs are supported')
    mapping={'CONV_2D':'Conv2DOptions','DEPTHWISE_CONV_2D':'DepthwiseConv2DOptions',
        'AVERAGE_POOL_2D':'Pool2DOptions','MAX_POOL_2D':'Pool2DOptions','FULLY_CONNECTED':'FullyConnectedOptions',
        'ADD':'AddOptions','RESHAPE':'ReshapeOptions','SOFTMAX':'SoftmaxOptions'}
    fields={'strideH':'stride_h','strideW':'stride_w','dilationHFactor':'dilation_h_factor',
        'dilationWFactor':'dilation_w_factor','depthMultiplier':'depth_multiplier',
        'filterHeight':'filter_height','filterWidth':'filter_width','keepNumDims':'keep_num_dims',
        'asymmetricQuantizeInputs':'asymmetric_quantize_inputs','beta':'beta'}
    nodes=[];available=set(inputs)|{t['index'] for t in tensors if t['constant_bytes']}
    for index in range(graph.OperatorsLength()):
        operator=graph.Operators(index);opcode=model.OperatorCodes(operator.OpcodeIndex())
        code=max(opcode.BuiltinCode(),opcode.DeprecatedBuiltinCode());name=builtins.get(code)
        if name not in mapping or opcode.CustomCode() or not 1<=opcode.Version()<=4:
            raise ValueError('Unsupported TFLite operator or version: '+str(name))
        if (operator.CustomOptionsLength() or operator.IntermediatesLength() or
                operator.BuiltinOptions2Type() or any(vector(operator,'MutatingVariableInputs',bool)) or
                operator.LargeCustomOptionsOffset() or operator.LargeCustomOptionsSize()):
            raise ValueError('Unsupported extended operator data')
        ins=vector(operator,'Inputs',int);outs=vector(operator,'Outputs',int)
        if (len(outs)!=1 or outs[0]<0 or outs[0]>=len(tensors) or outs[0] in available or
                not ins or ins[0] not in available or any(i!=-1 and i not in available for i in ins)):
            raise ValueError('Invalid or unsupported graph topology')
        if tensors[ins[0]]['dtype']!='int8' or tensors[outs[0]]['dtype']!='int8':
            raise ValueError('Only INT8 operator inputs and outputs are supported')
        expected_type=getattr(schema.BuiltinOptions,mapping[name])
        options={}
        if operator.BuiltinOptionsType()==0 and name=='RESHAPE':
            values={}
        elif operator.BuiltinOptionsType()!=expected_type:
            raise ValueError('Builtin option type differs from its operator')
        else:
            decoded=schema.BuiltinOptionsCreator(expected_type,operator.BuiltinOptions())
            if decoded is None:raise ValueError('TFLite options cannot be decoded')
            values=vars(decoded);defaults=vars(type(decoded)())
            for key,value in values.items():
                if key in fields:options[fields[key]]=value
                elif key=='padding':options['padding']=_TOOLS.enum_names(schema.Padding)[value]
                elif key=='fusedActivationFunction':
                    options['fused_activation_function']=_TOOLS.enum_names(schema.ActivationFunctionType)[value]
                elif key!='newShape' and not np.array_equal(value,defaults[key]):
                    raise ValueError('Unsupported nondefault builtin option: '+key)
        if options.get('asymmetric_quantize_inputs',False):
            raise ValueError('Asymmetric dynamic input quantization is unsupported')
        if 'newShape' in values and values['newShape'] is not None and len(values['newShape']):
            options['new_shape']=[int(d) for d in values['newShape']]
        if name in ('CONV_2D','DEPTHWISE_CONV_2D'):
            if len(ins) not in (2,3) or ins[1]<0 or tensors[ins[1]]['dtype']!='int8':
                raise ValueError('Unsupported convolution operands')
            weight=tensors[ins[1]]
            if len(weight['shape'])!=4:raise ValueError('Unsupported convolution weights')
            if name=='CONV_2D' and tensors[ins[0]]['shape'][-1]!=weight['shape'][-1]:
                raise ValueError('Grouped convolution is unsupported')
            options.update(kernel_h=weight['shape'][1],kernel_w=weight['shape'][2])
        if name=='FULLY_CONNECTED' and (len(ins) not in (2,3) or ins[1]<0 or
                tensors[ins[1]]['dtype']!='int8' or len(tensors[ins[1]]['shape'])!=2):
            raise ValueError('Unsupported fully connected operands')
        if name in ('CONV_2D','DEPTHWISE_CONV_2D','FULLY_CONNECTED') and len(ins)==3 and ins[2]>=0:
            if tensors[ins[2]]['dtype']!='int32' or not tensors[ins[2]]['constant_bytes']:
                raise ValueError('Only constant INT32 bias is supported')
        if name in ('MAX_POOL_2D','AVERAGE_POOL_2D'):
            if len(ins)!=1:raise ValueError('Unsupported pooling operands')
            options.update(kernel_h=options['filter_height'],kernel_w=options['filter_width'])
        if name=='ADD' and (len(ins)!=2 or any(tensors[i]['dtype']!='int8' or
                tensors[i]['shape']!=tensors[outs[0]]['shape'] for i in ins)):
            raise ValueError('Broadcast Add is unsupported')
        if name in ('CONV_2D','DEPTHWISE_CONV_2D','MAX_POOL_2D','AVERAGE_POOL_2D'):
            source=tensors[ins[0]]['shape'];target=tensors[outs[0]]['shape']
            sh,sw=options['stride_h'],options['stride_w'];kh,kw=options['kernel_h'],options['kernel_w']
            dh,dw=options.get('dilation_h_factor',1),options.get('dilation_w_factor',1)
            if len(source)!=4 or len(target)!=4 or min(sh,sw,kh,kw,dh,dw)<=0 or source[0]!=target[0]:
                raise ValueError('Unsupported spatial operator dimensions')
            if options['padding']=='SAME':
                spatial=[(source[1]+sh-1)//sh,(source[2]+sw-1)//sw]
            elif options['padding']=='VALID':
                spatial=[(source[1]-(kh-1)*dh-1)//sh+1,(source[2]-(kw-1)*dw-1)//sw+1]
            else:raise ValueError('Unsupported padding')
            if target[1:3]!=spatial:raise ValueError('Spatial output dimensions do not match the operator')
            if name=='CONV_2D' and target[-1]!=tensors[ins[1]]['shape'][0]:
                raise ValueError('Convolution channel dimensions differ')
            if name=='DEPTHWISE_CONV_2D' and (options['depth_multiplier']!=1 or
                    tensors[ins[1]]['shape'][0]!=1 or source[-1]!=target[-1] or
                    tensors[ins[1]]['shape'][-1]!=target[-1]):
                raise ValueError('Only channel-multiplier-one depthwise convolution is supported')
            if name in ('MAX_POOL_2D','AVERAGE_POOL_2D') and (source[-1]!=target[-1] or
                    tensors[ins[0]]['quantization']!=tensors[outs[0]]['quantization']):
                raise ValueError('Pooling requires identical input and output quantization')
        if name=='FULLY_CONNECTED':
            source=tensors[ins[0]]['shape'];target=tensors[outs[0]]['shape'];oc,ic=tensors[ins[1]]['shape']
            if math.prod(source)%ic:raise ValueError('Fully connected reduction dimensions differ')
            expected=source[:-1]+[oc] if options['keep_num_dims'] else [math.prod(source)//ic,oc]
            if target!=expected or (options['keep_num_dims'] and source[-1]!=ic):
                raise ValueError('Unsupported fully connected output dimensions')
        if name=='RESHAPE':
            target=values.get('newShape')
            if len(ins)==2:
                tensor=graph.Tensors(ins[1]);buffer=model.Buffers(tensor.Buffer())
                if tensors[ins[1]]['dtype']!='int32' or not buffer.DataLength():
                    raise ValueError('Reshape requires a constant INT32 shape')
                target=np.frombuffer(buffer.DataAsNumpy().tobytes(),dtype='<i4').tolist()
            elif len(ins)!=1:raise ValueError('Unsupported reshape operands')
            if target is None:raise ValueError('Missing reshape target')
            target=[int(d) for d in target]
            if target.count(-1)>1 or any(d<=0 and d!=-1 for d in target):
                raise ValueError('Unsupported reshape target')
            count=math.prod(tensors[ins[0]]['shape']);known=math.prod(d for d in target if d!=-1)
            if -1 in target:
                if count%known:raise ValueError('Invalid inferred reshape dimension')
                target[target.index(-1)]=count//known
            if target!=tensors[outs[0]]['shape'] or math.prod(target)!=count:
                raise ValueError('Reshape target differs from the actual output')
        nodes.append({'index':index,'opcode':code,'op':name,'version':opcode.Version(),'inputs':ins,'outputs':outs,
            'options':options,'input_shapes':[tensors[i]['shape'] if i>=0 else None for i in ins],
            'output_shapes':[tensors[i]['shape'] for i in outs]})
        available.update(outs)
    if any(index not in available for index in outputs):raise ValueError('Graph output is not produced')
    return {'subgraphs':1,'inputs':inputs,'outputs':outputs,'tensors':tensors,'nodes':nodes}


def _parameters(node,metadata):
    op=node['op'];ins=node['inputs'];out=metadata[node['outputs'][0]]
    def scale(index):
        tensor=metadata[index]
        if len(tensor['scales'])!=1 or len(tensor['zero_points'])!=1:
            raise ValueError('Expected per-tensor activation quantization')
        return tensor['scales'][0]
    if op=='SOFTMAX':
        source=metadata[ins[0]];beta=node['options']['beta']
        if (len(ins)!=1 or source['dtype']!='int8' or out['dtype']!='int8' or source['shape']!=out['shape'] or
                not source['shape'] or source['shape'][-1]>4095 or
                out['scales']!=[1/256] or out['zero_points']!=[-128] or
                not math.isfinite(beta) or beta<=0):
            raise ValueError('Unsupported INT8 Softmax shape or output quantization')
        real=min(beta*scale(ins[0])*(1<<26),float((1<<31)-1))
        if not real>1:raise ValueError('Softmax input scale is outside the supported preprocessing range')
        fraction,shift=math.frexp(real);multiplier=round(fraction*(1<<31))
        if multiplier==(1<<31):multiplier//=2;shift+=1
        if not 0<multiplier<(1<<31) or not 0<=shift<=31:
            raise ValueError('Unsupported Softmax fixed-point scaling')
        return {'multiplier':multiplier,'shift':shift,'diff_min':-((31<<26)//(1<<shift))}
    if op in ('CONV_2D','DEPTHWISE_CONV_2D','FULLY_CONNECTED'):
        weight=metadata[ins[1]]
        if not weight['constant_bytes'] or any(weight['zero_points']):
            raise ValueError('Only constant symmetric INT8 weights are supported')
        channels=out['shape'][-1]
        if len(weight['scales']) not in (1,channels):raise ValueError('Unsupported weight quantization')
        dimension=3 if op=='DEPTHWISE_CONV_2D' else 0
        if len(weight['scales'])>1 and weight['quantized_dimension']!=dimension:
            raise ValueError('Unsupported per-channel weight dimension')
        scales=weight['scales'] if len(weight['scales'])>1 else weight['scales']*channels
        if len(ins)==3 and ins[2]>=0:
            bias=metadata[ins[2]]
            bias_scales=bias['scales'] if len(bias['scales'])>1 else bias['scales']*channels
            if (bias['shape']!=[channels] or any(bias['zero_points']) or len(bias_scales)!=channels or
                    any(not math.isclose(b,scale(ins[0])*w,rel_tol=1e-6,abs_tol=1e-30) for b,w in zip(bias_scales,scales))):
                raise ValueError('Unsupported bias quantization')
        values=[_TOOLS.quantize_multiplier(scale(ins[0])*s/scale(out['index'])) for s in scales]
        if any(not -31<=shift<=30 for _,shift in values):raise ValueError('Unsupported requantization shift')
        return {'multipliers':[m for m,_ in values],'shifts':[s for _,s in values]}
    if op=='ADD':
        first,second=scale(ins[0]),scale(ins[1]);twice=2*max(first,second);left=20
        values=[_TOOLS.quantize_multiplier(s) for s in (first/twice,second/twice,twice/((1<<left)*scale(out['index'])))]
        if any(not -31<=shift<=30 for _,shift in values):raise ValueError('Unsupported Add shift')
        return {'left_shift':left,'multipliers':[m for m,_ in values],'shifts':[s for _,s in values]}
    return {}


def verify(directory,schema,*,softmax_reference=None):
    directory=Path(directory).resolve()
    validate_model(directory)
    manifest=json.loads((directory/'manifest.json').read_text())
    if directory.name!=manifest['name']:
        raise ValueError('Prepared directory name differs from the model identity')
    if not manifest['samples'] or not manifest['graph']['nodes']:
        raise ValueError('Integer graph validation requires samples and graph nodes')
    indices=[sample['sample_index'] for sample in manifest['samples']]
    if len(indices)!=len(set(indices)):
        raise ValueError('Prepared sample indices are duplicated')
    blob=_payload(directory,manifest['model'])
    if blob[4:8]!=b'TFL3':raise ValueError('Input is not a supported TFLite flatbuffer')
    model=schema.Model.GetRootAsModel(blob,0)
    actual_graph=rebuild_graph(schema,model)
    if manifest['graph']!=actual_graph:
        raise ValueError('Prepared graph differs from the actual TFLite graph')
    graph=model.Subgraphs(0)
    metadata={t['index']:t for t in actual_graph['tensors']}
    constants={}
    for i,t in metadata.items():
        buffer=model.Buffers(graph.Tensors(i).Buffer())
        if buffer.DataLength():
            constants[i]=np.frombuffer(buffer.DataAsNumpy().tobytes(),dtype=t['dtype']).reshape(t['shape'])
    reports=[];softmax_checks=[]
    for sample in manifest['samples']:
        tensors=dict(constants)
        tensor=sample['input']
        input_index=actual_graph['inputs'][0];output_index=actual_graph['outputs'][0]
        def checked_tensor(record,index):
            expected=metadata[index]
            if record['tensor_index']!=index or record['shape']!=expected['shape'] or record['dtype']!=expected['dtype']:
                raise ValueError('Prepared tensor descriptor differs from the actual graph')
            return _payload(directory,record)
        input_bytes=checked_tensor(tensor,input_index)
        tensors[input_index]=np.frombuffer(input_bytes,dtype=np.int8).reshape(tensor['shape'])
        checked=0;outputs=0
        if len(sample['nodes'])!=len(actual_graph['nodes']):raise ValueError('Incomplete per-node reference')
        for node,expected in zip(actual_graph['nodes'],sample['nodes']):
            op=node['op'];options=node['options'];indices=node['inputs'];out=node['outputs'][0]
            out_meta=metadata[out];out_shape=out_meta['shape'];out_zp=out_meta['zero_points'][0]
            source=tensors[indices[0]].astype(np.int64)
            zp=metadata[indices[0]]['zero_points'][0]
            if any(expected[key]!=node[field] for key,field in (('index','index'),('operator_index','index'),('op','op'),('opcode','opcode'))) or expected['output_index']!=0:
                raise ValueError('Per-node reference identity differs from the actual graph')
            parameters=_parameters(node,metadata)
            recorded=expected['integer_parameters']
            if op in ('CONV_2D','DEPTHWISE_CONV_2D','FULLY_CONNECTED'):
                recorded=dict(recorded)
                if set(recorded)!=set(parameters):raise ValueError('Unsupported integer parameter fields')
                for key in ('multipliers','shifts'):
                    if len(recorded[key])==1:recorded[key]=recorded[key]*len(parameters[key])
            if parameters!=recorded:raise ValueError('Prepared integer parameters differ from actual quantization')
            golden=np.frombuffer(checked_tensor(expected,out),dtype=expected['dtype']).reshape(expected['shape'])
            if op=='SOFTMAX':
                if softmax_reference is None:softmax_reference=_softmax_reference(readonly=(directory,))
                result=softmax_reference.evaluate(source,parameters,beta=options['beta'],
                    input_scale=metadata[indices[0]]['scales'][0])
                if result.dtype!=np.int8 or list(result.shape)!=out_shape:
                    raise ValueError('Softmax reference returned an invalid tensor')
                softmax_checks.append({'operator_index':node['index'],
                    'input_sha256':hashlib.sha256(source.astype(np.int8).tobytes()).hexdigest(),
                    'output_sha256':hashlib.sha256(result.tobytes()).hexdigest(),'parameters':parameters})
            elif op in ('CONV_2D','DEPTHWISE_CONV_2D','AVERAGE_POOL_2D','MAX_POOL_2D'):
                kh,kw=options['kernel_h'],options['kernel_w'];sh,sw=options['stride_h'],options['stride_w']
                dh,dw=options.get('dilation_h_factor',1),options.get('dilation_w_factor',1)
                _,ih,iw,ic=source.shape;_,oh,ow,oc=out_shape
                ph=max(0,(oh-1)*sh+(kh-1)*dh+1-ih)//2 if options['padding']=='SAME' else 0
                pw=max(0,(ow-1)*sw+(kw-1)*dw+1-iw)//2 if options['padding']=='SAME' else 0
                accum=np.zeros(out_shape,dtype=np.int64)
                count=np.zeros((1,oh,ow,1),dtype=np.int64)
                if op=='MAX_POOL_2D':accum.fill(-128)
                if op in ('CONV_2D','DEPTHWISE_CONV_2D'):
                    weight=tensors[indices[1]].astype(np.int64)
                    accum+=tensors[indices[2]].astype(np.int64) if len(indices)>2 and indices[2]>=0 else 0
                for ky in range(kh):
                    iy=np.arange(oh)*sh+ky*dh-ph;valid_y=(iy>=0)&(iy<ih)
                    for kx in range(kw):
                        ix=np.arange(ow)*sw+kx*dw-pw;valid_x=(ix>=0)&(ix<iw)
                        valid=(valid_y[:,None]&valid_x[None,:])[None,:,:,None]
                        pixels=source[:,np.clip(iy,0,ih-1)[:,None],np.clip(ix,0,iw-1)[None,:],:]
                        if op=='CONV_2D':
                            accum+=np.tensordot(np.where(valid,pixels-zp,0),weight[:,ky,kx,:],axes=([-1],[-1]))
                        elif op=='DEPTHWISE_CONV_2D':
                            if options['depth_multiplier']!=1:raise ValueError('Depth multiplier must be one')
                            accum+=np.where(valid,pixels-zp,0)*weight[0,ky,kx,:]
                        elif op=='AVERAGE_POOL_2D':
                            accum+=np.where(valid,pixels,0);count+=valid
                        else:accum=np.maximum(accum,np.where(valid,pixels,-128))
                if op in ('CONV_2D','DEPTHWISE_CONV_2D'):result=requant(accum,parameters)+out_zp
                elif op=='AVERAGE_POOL_2D':result=rne(accum,count)
                else:result=accum
            elif op=='FULLY_CONNECTED':
                weight=tensors[indices[1]].astype(np.int64)
                result=(source.reshape(-1,weight.shape[-1])-zp)@weight.T
                if len(indices)>2 and indices[2]>=0:result+=tensors[indices[2]].astype(np.int64)
                result=requant(result,parameters)+out_zp
            elif op=='ADD':
                other=tensors[indices[1]].astype(np.int64);other_zp=metadata[indices[1]]['zero_points'][0]
                mult=parameters['multipliers'];shift=parameters['shifts'];left=parameters['left_shift']
                a=rne((source-zp)*(1<<left)*mult[0],1<<(31-shift[0]))
                b=rne((other-other_zp)*(1<<left)*mult[1],1<<(31-shift[1]))
                result=rne((a+b)*mult[2],1<<(31-shift[2]))+out_zp
            elif op=='RESHAPE':result=source.reshape(out_shape)
            else:raise ValueError('Unsupported operator '+op)
            lo,hi=limits(out_meta,options.get('fused_activation_function','NONE'))
            actual=np.clip(result,lo,hi).astype(np.int8).reshape(out_shape)
            if not np.array_equal(actual,golden):
                location=tuple(np.argwhere(actual!=golden)[0])
                raise ValueError(f'{manifest["name"]} sample {sample["sample_index"]} node {node["index"]} at {location}: {actual[location]} != {golden[location]}')
            tensors[out]=actual;checked+=1;outputs+=actual.size
        if checked==0 or outputs==0:
            raise ValueError('Sample contains no independently checked integer outputs')
        final=checked_tensor(sample['output'],output_index)
        if tensors[output_index].tobytes()!=final:raise ValueError('Final sample output differs from the evaluated graph')
        reports.append({'input_sha256':hashlib.sha256(input_bytes).hexdigest(),
            'output_sha256':hashlib.sha256(final).hexdigest(),'nodes':checked,'outputs':outputs,'passed':True})
    value={'model':manifest['name'],'model_sha256':hashlib.sha256(blob).hexdigest(),'samples':reports,'passed':True}
    if softmax_checks:value.update(softmax_checks=softmax_checks,softmax_reference=softmax_reference.receipt)
    return value

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--prepared',type=Path,required=True);p.add_argument('--out',type=Path,required=True)
    p.add_argument('--schema-root',type=Path,default=ROOT,help='只读schema源码仓库')
    p.add_argument('--softmax-build-root',type=Path,help='独立Softmax参考库的build父目录')
    p.add_argument('--cxx',default='g++')
    args=p.parse_args();args.out=resolve_build_directory(args.out)
    prepared=args.prepared.resolve()
    schema_root=args.schema_root.resolve()
    schema_directory=schema_root/'drivers/tflm/tflm/tflite-micro/tensorflow/lite/python'
    inputs=[prepared,schema_directory.resolve()]+([schema_root] if schema_root!=ROOT else [])
    if any(args.out.is_relative_to(path) or path.is_relative_to(args.out) for path in inputs):
        p.error('Report output must be outside the read-only inputs')
    if args.out.exists():
        p.error('Report output already exists: '+str(args.out))
    schema=load_schema(args.schema_root)
    reference=_softmax_reference(args.softmax_build_root,args.cxx,readonly=inputs)
    reports=[verify(args.prepared/name,schema,softmax_reference=reference) for name in MODELS]
    value={'passed':True,'reference':'Independent integer graph evaluation with quotient and remainder RNE',
            'softmax_supported':True,'softmax_reference':reference.receipt,'models':reports}
    args.out.parent.mkdir(parents=True,exist_ok=True)
    with args.out.open('x') as stream:
        stream.write(json.dumps(value,indent=2)+'\n')
    print(json.dumps(value,indent=2))
    return 0

if __name__=='__main__':raise SystemExit(main())
