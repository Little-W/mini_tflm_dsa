#!/usr/bin/env python3
"""Check integer inputs, report snapshots and command exit status."""
from contextlib import redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock,patch

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT))
from verif.tflm.model_benchmark import report, verify_integer_graph as integer_graph


class ReportValidationTests(unittest.TestCase):
    def setUp(self):
        parent=ROOT/'build/verification/unit/model_report_validation'
        parent.mkdir(parents=True,exist_ok=True)
        temporary=tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(temporary.cleanup)
        self.directory=Path(temporary.name)

    def model(self,signature=None,operator_name='RESHAPE'):
        import flatbuffers
        import numpy as np
        schema=integer_graph.load_schema()
        self.model_dir=self.directory/'mnist_cnn'
        self.model_dir.mkdir()
        width=2 if operator_name=='SOFTMAX' else 1
        def payload(name,data,index=None):
            path=self.model_dir/name
            path.parent.mkdir(parents=True,exist_ok=True)
            path.write_bytes(data)
            value={'path':name,'bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()}
            if index is not None:value.update(tensor_index=index,dtype='int8',shape=[width])
            return value
        tensors=[]
        for index,name in enumerate((b'input',b'output')):
            tensor=schema.TensorT();tensor.name=name;tensor.shape=np.array([width],dtype=np.int32)
            if signature is not None:tensor.shapeSignature=np.array(signature,dtype=np.int32)
            tensor.type=schema.TensorType.INT8;tensor.buffer=0
            scale=(1/16 if index==0 else 1/256) if operator_name=='SOFTMAX' else 1.0
            zero=-128 if operator_name=='SOFTMAX' and index==1 else 0
            quant=schema.QuantizationParametersT();quant.scale=np.array([scale],dtype=np.float32)
            quant.zeroPoint=np.array([zero],dtype=np.int64);quant.quantizedDimension=0
            tensor.quantization=quant;tensors.append(tensor)
        code=getattr(schema.BuiltinOperator,operator_name)
        opcode=schema.OperatorCodeT();opcode.builtinCode=code
        opcode.deprecatedBuiltinCode=code;opcode.version=2 if operator_name=='SOFTMAX' else 1
        operator=schema.OperatorT();operator.opcodeIndex=0
        operator.inputs=np.array([0],dtype=np.int32);operator.outputs=np.array([1],dtype=np.int32)
        if operator_name=='SOFTMAX':
            operator.builtinOptionsType=schema.BuiltinOptions.SoftmaxOptions
            operator.builtinOptions=schema.SoftmaxOptionsT();operator.builtinOptions.beta=1.0
        else:
            operator.builtinOptionsType=schema.BuiltinOptions.ReshapeOptions
            operator.builtinOptions=schema.ReshapeOptionsT();operator.builtinOptions.newShape=np.array([1],dtype=np.int32)
        subgraph=schema.SubGraphT();subgraph.tensors=tensors;subgraph.operators=[operator]
        subgraph.inputs=np.array([0],dtype=np.int32);subgraph.outputs=np.array([1],dtype=np.int32)
        native=schema.ModelT();native.version=3;native.operatorCodes=[opcode]
        native.subgraphs=[subgraph];native.buffers=[schema.BufferT()]
        builder=flatbuffers.Builder(1024);builder.Finish(native.Pack(builder),file_identifier=b'TFL3')
        blob=bytes(builder.Output())
        model=payload('payload/renamed-model.bin',blob)
        input_bytes=b'\x00\x01' if operator_name=='SOFTMAX' else b'\x07'
        output_bytes=b'\xfc\x04' if operator_name=='SOFTMAX' else b'\x07'
        source=payload('input.bin',input_bytes,0)
        target=payload('node-output.bin',output_bytes,1)
        target.update(integer_parameters={},index=0,operator_index=0,op=operator_name,opcode=code,output_index=0)
        final=payload('output.bin',output_bytes,1)
        manifest={'name':'mnist_cnn','model':model,
            'graph':integer_graph.rebuild_graph(schema,schema.Model.GetRootAsModel(blob,0)),
            'samples':[{'sample_index':0,'input':source,'output':final,'nodes':[target]}]}
        target['integer_parameters']=integer_graph._parameters(manifest['graph']['nodes'][0],
            {tensor['index']:tensor for tensor in manifest['graph']['tensors']})
        (self.model_dir/'manifest.json').write_text(json.dumps(manifest))
        return manifest,schema,blob

    def test_integer_graph_reads_the_manifest_model_path(self):
        _,schema,blob=self.model()
        with patch.object(integer_graph,'validate_model'),patch.object(schema.Model,'GetRootAsModel',wraps=schema.Model.GetRootAsModel) as parse:
            result=integer_graph.verify(self.model_dir,schema)
        self.assertTrue(result['passed'])
        self.assertEqual(result['samples'][0]['nodes'],1)
        parse.assert_called_once_with(blob,0)
        self.assertEqual(result['samples'][0]['input_sha256'],hashlib.sha256(b'\x07').hexdigest())
        self.assertFalse((self.model_dir/'model.tflite').exists())

    def test_integer_graph_rejects_empty_samples_and_nodes(self):
        manifest,schema,_=self.model()
        for empty in ('samples','nodes'):
            value=json.loads(json.dumps(manifest))
            if empty=='samples':value['samples']=[]
            else:value['graph']['nodes']=[]
            (self.model_dir/'manifest.json').write_text(json.dumps(value))
            with self.subTest(empty=empty),patch.object(integer_graph,'validate_model'):
                with self.assertRaises(ValueError):integer_graph.verify(self.model_dir,schema)

    def test_graph_metadata_must_match_actual_tflite(self):
        manifest,schema,_=self.model()
        for change in ('operator','shape','quantization','options','outputs'):
            value=json.loads(json.dumps(manifest))
            if change=='operator':value['graph']['nodes'][0]['op']='ADD'
            elif change=='shape':value['graph']['tensors'][0]['shape']=[2]
            elif change=='quantization':
                value['graph']['tensors'][0]['scales']=[0.5]
                value['graph']['tensors'][0]['quantization']['scales']=[0.5]
            elif change=='options':value['graph']['nodes'][0]['options']['new_shape']=[2]
            else:value['graph']['outputs']=[0]
            (self.model_dir/'manifest.json').write_text(json.dumps(value))
            with self.subTest(change=change),patch.object(integer_graph,'validate_model'):
                with self.assertRaisesRegex(ValueError,'actual TFLite graph'):
                    integer_graph.verify(self.model_dir,schema)

    def test_shape_signature_wildcard_keeps_concrete_dimensions(self):
        manifest,schema,_=self.model(signature=[-1])
        self.assertEqual(manifest['graph']['tensors'][0]['shape'],[1])
        with patch.object(integer_graph,'validate_model'):
            value=integer_graph.verify(self.model_dir,schema)
        self.assertTrue(value['passed'])
        self.assertEqual(value['samples'][0]['input_sha256'],hashlib.sha256(b'\x07').hexdigest())

    def test_shape_signature_checks_rank_and_known_dimensions(self):
        shape=[1,28,28,1]
        for signature in ([],shape,[-1,28,28,1],[-1,-1,-1,-1]):
            with self.subTest(signature=signature):
                integer_graph._validate_shape_signature(shape,signature)
        for signature in ([1,28,28],[-1,27,28,1],[0,28,28,1],[-2,28,28,1]):
            with self.subTest(signature=signature):
                with self.assertRaises(ValueError):
                    integer_graph._validate_shape_signature(shape,signature)
        for concrete in ([-1,28,28,1],[0,28,28,1]):
            with self.subTest(concrete=concrete):
                with self.assertRaises(ValueError):
                    integer_graph._validate_shape_signature(concrete,[-1,28,28,1])

    def test_shape_signature_does_not_allow_sample_resize(self):
        manifest,schema,_=self.model(signature=[-1])
        (self.model_dir/'input.bin').write_bytes(b'\x07\x08')
        manifest['samples'][0]['input'].update(shape=[2],bytes=2,sha256=hashlib.sha256(b'\x07\x08').hexdigest())
        (self.model_dir/'manifest.json').write_text(json.dumps(manifest))
        with patch.object(integer_graph,'validate_model'):
            with self.assertRaisesRegex(ValueError,'tensor descriptor'):
                integer_graph.verify(self.model_dir,schema)

    def test_rebuild_rejects_invalid_shape_signature(self):
        with self.assertRaisesRegex(ValueError,'shape signature'):
            self.model(signature=[0])

    def test_integer_graph_rejects_mislabeled_directory(self):
        manifest,schema,_=self.model();manifest['name']='resnet8_cifar10'
        (self.model_dir/'manifest.json').write_text(json.dumps(manifest))
        with patch.object(integer_graph,'validate_model'):
            with self.assertRaisesRegex(ValueError,'directory name'):
                integer_graph.verify(self.model_dir,schema)

    def test_final_output_must_match_evaluated_graph(self):
        manifest,schema,_=self.model()
        (self.model_dir/'output.bin').write_bytes(b'\x08')
        manifest['samples'][0]['output']['sha256']=hashlib.sha256(b'\x08').hexdigest()
        (self.model_dir/'manifest.json').write_text(json.dumps(manifest))
        with patch.object(integer_graph,'validate_model'):
            with self.assertRaisesRegex(ValueError,'Final sample output'):
                integer_graph.verify(self.model_dir,schema)

    def test_softmax_parameters_use_actual_quantization(self):
        node={'op':'SOFTMAX','inputs':[0],'outputs':[1],'options':{'beta':1.0}}
        metadata={0:{'dtype':'int8','shape':[1,2],'scales':[1/16],'zero_points':[0]},
                  1:{'dtype':'int8','shape':[1,2],'scales':[1/256],'zero_points':[-128]}}
        self.assertEqual(integer_graph._parameters(node,metadata),
                         {'multiplier':1073741824,'shift':23,'diff_min':-248})
        for change in ('output_scale','output_zero_point','beta','shape','input_scale'):
            altered=json.loads(json.dumps(metadata));altered={int(key):value for key,value in altered.items()}
            selected=json.loads(json.dumps(node))
            if change=='output_scale':altered[1]['scales']=[1/128]
            elif change=='output_zero_point':altered[1]['zero_points']=[0]
            elif change=='beta':selected['options']['beta']=0
            elif change=='shape':altered[1]['shape']=[2,1]
            else:altered[0]['scales']=[1e-12]
            with self.subTest(change=change):
                with self.assertRaises(ValueError):integer_graph._parameters(selected,altered)

    def test_softmax_uses_computed_input_and_reference_result(self):
        import numpy as np
        _,schema,_=self.model(operator_name='SOFTMAX')
        backend=SimpleNamespace(evaluate=Mock(return_value=np.array([-4,4],dtype=np.int8)),receipt={'engine':'test'})
        with patch.object(integer_graph,'validate_model'):
            value=integer_graph.verify(self.model_dir,schema,softmax_reference=backend)
        self.assertTrue(value['passed']);backend.evaluate.assert_called_once()
        args,kwargs=backend.evaluate.call_args
        np.testing.assert_array_equal(args[0],[0,1])
        self.assertEqual(args[1],{'multiplier':1073741824,'shift':23,'diff_min':-248})
        self.assertEqual(kwargs,{'beta':1.0,'input_scale':1/16})
        self.assertEqual(value['samples'][0]['output_sha256'],hashlib.sha256(b'\xfc\x04').hexdigest())

    def test_softmax_rejects_forged_reference_output(self):
        import numpy as np
        manifest,schema,_=self.model(operator_name='SOFTMAX')
        for record in (manifest['samples'][0]['nodes'][0],manifest['samples'][0]['output']):
            (self.model_dir/record['path']).write_bytes(b'\xfd\x03')
            record['sha256']=hashlib.sha256(b'\xfd\x03').hexdigest()
        (self.model_dir/'manifest.json').write_text(json.dumps(manifest))
        backend=SimpleNamespace(evaluate=Mock(return_value=np.array([-4,4],dtype=np.int8)),receipt={'engine':'test'})
        with patch.object(integer_graph,'validate_model'):
            with self.assertRaises(ValueError):integer_graph.verify(self.model_dir,schema,softmax_reference=backend)
        np.testing.assert_array_equal(backend.evaluate.call_args.args[0],[0,1])

    def test_softmax_rejects_forged_parameters_before_evaluation(self):
        manifest,schema,_=self.model(operator_name='SOFTMAX')
        manifest['samples'][0]['nodes'][0]['integer_parameters']['multiplier']+=1
        (self.model_dir/'manifest.json').write_text(json.dumps(manifest))
        backend=SimpleNamespace(evaluate=Mock(),receipt={'engine':'test'})
        with patch.object(integer_graph,'validate_model'):
            with self.assertRaisesRegex(ValueError,'actual quantization'):
                integer_graph.verify(self.model_dir,schema,softmax_reference=backend)
        backend.evaluate.assert_not_called()

    def test_actual_mnist_rebuild_matches_project_parser(self):
        import numpy as np
        path=ROOT/'drivers/tflm/models/mnist_cnn/mnist_cnn_int8.tflite'
        expected='88df1be547cd6d8e73e56e88ed008514a5bd120bb840a5846cd3d4a573bf0589'
        blob=path.read_bytes();self.assertEqual(hashlib.sha256(blob).hexdigest(),expected)
        schema=integer_graph.load_schema()
        decoded=schema.Model.GetRootAsModel(blob,0)
        shapes={0:[1,28,28,1],10:[1,28,28,8],11:[1,14,14,8],12:[1,14,14,16],
                13:[1,7,7,16],14:[1,784],15:[1,64],16:[1,10],17:[1,10]}
        for index,shape in shapes.items():
            tensor=decoded.Subgraphs(0).Tensors(index)
            self.assertEqual(integer_graph._TOOLS.vector(tensor,'Shape',int),shape)
            self.assertEqual(integer_graph._TOOLS.vector(tensor,'ShapeSignature',int),[-1,*shape[1:]])
        rebuilt=integer_graph.rebuild_graph(schema,decoded)
        inventory,layers=integer_graph._TOOLS.parse_model(schema,np,'mnist_cnn',path,expected)
        self.assertEqual(len(rebuilt['nodes']),len(inventory['operator_inventory']))
        for node,old in zip(rebuilt['nodes'],inventory['operator_inventory']):
            def references(indices):
                return [None if index<0 else {key:(rebuilt['tensors'][index][key].upper() if key=='dtype'
                    else rebuilt['tensors'][index][key]) for key in ('index','name','shape','dtype')} for index in indices]
            actual={'subgraph_index':0,'operator_index':node['index'],'builtin_code':node['opcode'],
                'operator':node['op'],'operator_version':node['version'],
                'inputs':references(node['inputs']),'outputs':references(node['outputs'])}
            self.assertEqual(actual,old)
        for layer in layers:
            node=rebuilt['nodes'][layer['operator_index']]
            self.assertEqual(node['options'],{'stride_h':layer['stride_hw'][0],'stride_w':layer['stride_hw'][1],
                'dilation_h_factor':layer['dilation_hw'][0],'dilation_w_factor':layer['dilation_hw'][1],
                'padding':layer['padding']['mode'],'fused_activation_function':layer['fused_activation'],
                'kernel_h':layer['filter_shape'][1],'kernel_w':layer['filter_shape'][2]})
            for tensor in layer['tensors'].values():
                if tensor is None:continue
                actual=rebuilt['tensors'][tensor['index']]
                self.assertEqual(actual['scales'],tensor['quantization']['scale'])
                self.assertEqual(actual['zero_points'],tensor['quantization']['zero_point'])
                self.assertEqual(actual['quantized_dimension'],tensor['quantization']['quantized_dimension'])
        self.assertEqual(path.read_bytes(),blob)

    def test_report_generations_keep_empty_csv_and_prior_snapshots(self):
        destination=self.directory/'reports'
        first=report._publish(destination,{'functional_passed':True,'complete':True},
                              [{'model':'first'}],[],[])
        previous=Path(first['report_directory'])
        second=report._publish(destination,{'functional_passed':False,'complete':False},[],[],[])
        current=Path(second['report_directory'])
        self.assertNotEqual(previous,current)
        self.assertIn('first',(previous/'models.csv').read_text())
        self.assertEqual((current/'models.csv').read_bytes(),b'')
        self.assertEqual((destination/'models.csv').read_bytes(),b'')
        for name,digest in json.loads((current/'manifest.json').read_text())['sha256'].items():
            self.assertEqual(hashlib.sha256((current/name).read_bytes()).hexdigest(),digest)

    def test_existing_regular_report_files_are_preserved(self):
        destination=self.directory/'reports'
        destination.mkdir()
        (destination/'models.csv').write_text('existing\n')
        with self.assertRaises(FileExistsError):
            report._publish(destination,{'functional_passed':True,'complete':True},[],[],[])
        self.assertEqual((destination/'models.csv').read_text(),'existing\n')
        self.assertEqual({path.name for path in destination.iterdir()},{'models.csv'})

    def test_report_lock_rejects_external_symlink(self):
        destination=self.directory/'reports';destination.mkdir()
        external=self.directory/'external.lock';external.write_text('preserved')
        (destination/'.report.lock').symlink_to(external)
        with patch.object(report.os,'open') as opened:
            with self.assertRaisesRegex(ValueError,'private regular file'):
                report._publish(destination,{},[],[],[])
            opened.assert_not_called()
        self.assertEqual(external.read_text(),'preserved')
        self.assertEqual({path.name for path in destination.iterdir()},{'.report.lock'})

    def test_saved_passed_flag_requires_raw_case_files(self):
        out=self.directory/'measurement'
        prepared=self.directory/'prepared'
        model=prepared/'mnist_cnn'
        model.mkdir(parents=True)
        (model/'manifest.json').write_text(json.dumps({'name':'mnist_cnn','samples':[{'sample_index':0}],'graph':{'nodes':[]}}))
        case=out/'results/cases/mnist_cnn/sample_0000/perf_0'
        case.mkdir(parents=True)
        (case/'result.json').write_text(json.dumps({'model_id':'mnist_cnn','sample_index':0,
            'kind':'perf','mode':0,'mode_name':'software','passed':True,'case_dir':str(case)}))
        binary=out/'sim/obj/Vtb_model_benchmark'
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b'binary')
        source=Path(report.__file__).resolve()
        (out/'sim/build.json').write_text(json.dumps({'returncode':0,'sources_unchanged_during_build':True,
            'binary_sha256':hashlib.sha256(b'binary').hexdigest(),
            'source_sha256':{str(source.relative_to(ROOT)):hashlib.sha256(source.read_bytes()).hexdigest()},
            'profile':{'bus_width':64,'vector_pe_count':8},'picorv32_commit':'unit'}))
        selection={'models':['mnist_cnn'],'samples':{'mnist_cnn':[0]},'modes':[0],'kinds':['perf']}
        with patch.object(report,'validate_model'):
            value=report.summarize(out,prepared,selection=selection,destination=self.directory/'reports')
        self.assertFalse(value['functional_passed'])
        self.assertFalse(value['records_verified'])
        self.assertTrue(value['validation_errors'])

    def test_copied_result_cannot_reference_another_measurement(self):
        out=self.directory/'measurement'
        case=out/'results/cases/mnist_cnn/sample_0000/perf_0';case.mkdir(parents=True)
        old=self.directory/'old/results/cases/mnist_cnn/sample_0000/perf_0';old.mkdir(parents=True)
        value={'model_id':'mnist_cnn','sample_index':0,'kind':'perf','mode':0,'mode_name':'software',
               'passed':True,'case_dir':str(old)}
        (case/'result.json').write_text(json.dumps(value))
        (old/'result.json').write_text(json.dumps(value));before=(old/'result.json').read_bytes()
        selection={'models':['mnist_cnn'],'samples':{'mnist_cnn':[0]},'modes':[0],'kinds':['perf']}
        with self.assertRaisesRegex(ValueError,'does not belong'):
            report.summarize(out,self.directory/'prepared',selection=selection,destination=self.directory/'reports')
        self.assertEqual((old/'result.json').read_bytes(),before)
        self.assertFalse((self.directory/'reports').exists())

    def test_report_rejects_mislabeled_model_directory(self):
        prepared=self.directory/'prepared';model=prepared/'mnist_cnn';model.mkdir(parents=True)
        (model/'manifest.json').write_text(json.dumps({'name':'resnet8_cifar10'}))
        case=self.directory/'case';case.mkdir()
        value={'model_id':'mnist_cnn','sample_index':0,'kind':'perf','mode':0,'mode_name':'software',
               'prepared_dir':str(model)}
        (case/'case.json').write_text(json.dumps(value))
        with self.assertRaisesRegex(ValueError,'directory name'):
            report._verify_record(dict(value,case_dir=str(case)),prepared,None,None,ROOT,{})

    def test_cli_requires_functional_pass_and_completion(self):
        args=['--out',str(self.directory/'measurement'),'--prepared',str(self.directory/'prepared'),
              '--report-out',str(self.directory/'reports')]
        for passed,complete in ((False,False),(False,True),(True,False),(True,True)):
            value={'functional_passed':passed,'complete':complete,'report_directory':str(self.directory/'generated')}
            with self.subTest(passed=passed,complete=complete),patch.object(report,'summarize',return_value=value),redirect_stdout(io.StringIO()):
                self.assertEqual(report.main(args),0 if passed and complete else 1)

    def test_cli_rejects_output_ancestors_and_descendants(self):
        measurement=self.directory/'measurement'
        for output in (self.directory,measurement/'reports'):
            with self.subTest(output=output),patch.object(report,'summarize') as summarize,redirect_stdout(io.StringIO()):
                with self.assertRaises(SystemExit) as error:
                    report.main(['--out',str(measurement),'--prepared',str(self.directory/'prepared'),
                                 '--report-out',str(output)])
                self.assertEqual(error.exception.code,2)
                summarize.assert_not_called()


if __name__=='__main__':
    unittest.main()
