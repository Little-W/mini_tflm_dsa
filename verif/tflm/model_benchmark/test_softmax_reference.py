#!/usr/bin/env python3
"""Exercise the separately compiled TFLM INT8 Softmax reference."""
import hashlib
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT))
from verif.tflm.model_benchmark import softmax_reference,verify_integer_graph


class SoftmaxReferenceInputTests(unittest.TestCase):
    def test_reference_build_rejects_readonly_output_before_compilation(self):
        parent=ROOT/'build/verification/unit/softmax_reference_inputs'
        parent.mkdir(parents=True,exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as directory:
            source=Path(directory)/'prepared';source.mkdir()
            with patch.object(softmax_reference,'run_process') as process:
                with self.assertRaises(ValueError):softmax_reference._build(source,'g++',(source,))
                process.assert_not_called()
            self.assertEqual(list(source.iterdir()),[])


@unittest.skipUnless(shutil.which('g++'),'g++ is required for the native Softmax reference')
class NativeSoftmaxReferenceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        parent=ROOT/'build/verification/unit/softmax_native_reference'
        parent.mkdir(parents=True,exist_ok=True)
        cls.directory=Path(tempfile.mkdtemp(prefix='test-',dir=parent))
        cls.reference=softmax_reference.SoftmaxReference(cls.directory/'reference')
        cls.reference._ensure()
        node={'op':'SOFTMAX','inputs':[0],'outputs':[1],'options':{'beta':1.0}}
        metadata={0:{'dtype':'int8','shape':[2,2],'scales':[1/16],'zero_points':[0]},
                  1:{'dtype':'int8','shape':[2,2],'scales':[1/256],'zero_points':[-128]}}
        cls.parameters=verify_integer_graph._parameters(node,metadata)

    @classmethod
    def tearDownClass(cls):
        (cls.directory/'evaluations.json').write_text(json.dumps(cls.reference.receipt,indent=2)+'\n')

    def test_reference_computes_real_rows_without_golden_outputs(self):
        import numpy as np
        values=np.array([[-128,127],[7,7]],dtype=np.int8)
        original=values.copy()
        result=self.reference.evaluate(values,self.parameters,beta=1.0,input_scale=1/16)
        np.testing.assert_array_equal(result,[[-128,127],[0,0]])
        np.testing.assert_array_equal(values,original)
        call=self.reference.receipt['calls'][-1]
        self.assertEqual(call['input_sha256'],hashlib.sha256(values.tobytes()).hexdigest())
        self.assertEqual(call['output_sha256'],hashlib.sha256(result.tobytes()).hexdigest())

    def test_reference_rejects_parameters_that_differ_from_tflm(self):
        import numpy as np
        parameters=dict(self.parameters);parameters['multiplier']+=1
        before=len(self.reference.calls)
        with self.assertRaisesRegex(ValueError,'TFLM preprocessing'):
            self.reference.evaluate(np.array([0,0],dtype=np.int8),parameters,beta=1.0,input_scale=1/16)
        self.assertEqual(len(self.reference.calls),before)

    def test_reference_rejects_changed_object_artifact(self):
        path=self.reference.out/next(iter(self.reference.manifest['object_sha256']))
        original=path.read_bytes()
        try:
            path.write_bytes(original+b'changed')
            with self.assertRaisesRegex(ValueError,'artifacts changed'):self.reference._check()
        finally:
            path.write_bytes(original)

    def test_reference_rejects_int16_value_range(self):
        import numpy as np
        with self.assertRaises(ValueError):
            self.reference.evaluate(np.array([0,256],dtype=np.int16),self.parameters,beta=1.0,input_scale=1/16)


if __name__=='__main__':
    unittest.main()
