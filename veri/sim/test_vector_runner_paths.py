#!/usr/bin/env python3
"""检查向量寄存器与协同仿真入口的工作目录和构建文件保护。"""
import contextlib
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
from build_paths import ROOT


class VectorRunnerPathsTest(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/verification/uvm/vector_runner_path_tests'
        parent.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(temporary.cleanup)
        self.out = Path(temporary.name)
        self.calls = []

    def verify(self, args, kwargs):
        work = Path(kwargs['cwd'])
        self.assertTrue(work.is_relative_to(self.out))
        self.assertTrue(Path(kwargs['env']['TMPDIR']).is_relative_to(work))
        self.assertEqual(kwargs['env']['PYTHONDONTWRITEBYTECODE'], '1')
        self.calls.append((list(map(str, args)), work))
        return work

    def engine_module(self):
        here = ROOT / 'verif/vector/engine'
        with patch.object(sys, 'path', [str(here), *sys.path]):
            return runpy.run_path(str(here / 'run.py'))

    def test_engine_command_directory_and_environment(self):
        module = self.engine_module()
        script = ROOT / 'verif/vector/engine/run.py'
        before = hashlib.sha256(script.read_bytes()).hexdigest()
        work = self.out / 'engine'
        work.mkdir()
        payload = ("import json,os,pathlib,sys; "
                   "pathlib.Path('state.json').write_text(json.dumps({"
                   "'cwd':str(pathlib.Path.cwd()),'tmp':os.environ['TMPDIR'],"
                   "'no_cache':os.environ['PYTHONDONTWRITEBYTECODE'],'args':sys.argv[1:]})); "
                   "print('ENGINE_PATH_PASS')")
        module['command']([sys.executable, '-c', payload, 'relative/input.mem', '+MODE=unchanged'],
                          work / 'tool.log')
        state = json.loads((work / 'state.json').read_text())
        self.assertEqual(state, {'cwd': str(work), 'tmp': str(work / 'tmp'),
                                 'no_cache': '1', 'args': ['relative/input.mem', '+MODE=unchanged']})
        self.assertIn('ENGINE_PATH_PASS', (work / 'tool.log').read_text())
        self.assertEqual(hashlib.sha256(script.read_bytes()).hexdigest(), before)

    def test_engine_default_output_directory(self):
        module = self.engine_module()
        original_parse = argparse.ArgumentParser.parse_args
        captured = {}

        class ParsedDefaults(Exception):
            pass

        def parse(parser):
            captured['arguments'] = original_parse(parser, [])
            raise ParsedDefaults()

        with patch.object(argparse.ArgumentParser, 'parse_args', parse), self.assertRaises(ParsedDefaults):
            module['main']()
        self.assertEqual(captured['arguments'].out, ROOT / 'build/verification/vector/engine')

    def test_engine_rejects_source_and_symlink_outputs(self):
        module = self.engine_module()
        escaped = self.out / 'source_link'
        escaped.symlink_to(ROOT / 'test', target_is_directory=True)
        for output in (ROOT / 'test', escaped):
            with self.subTest(output=output), \
                    patch.object(sys, 'argv', ['run.py', '--out', str(output)]), \
                    patch('subprocess.run', side_effect=AssertionError('不应调用工具')), \
                    patch('shutil.which', side_effect=AssertionError('不应查询构建工具')), \
                    contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as result:
                    module['main']()
                self.assertEqual(result.exception.code, 2)

    def test_engine_rejects_duplicate_pe_before_tools(self):
        module = self.engine_module()
        with patch.object(sys, 'argv', ['run.py', '--out', str(self.out), '--pes', '8', '8']), \
                patch('shutil.which', side_effect=AssertionError('不应查询构建工具')), \
                contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as result:
                module['main']()
            self.assertEqual(result.exception.code, 2)
        self.assertEqual(list(self.out.iterdir()), [])

    def test_engine_runs_and_replays_preserve_builds(self):
        module = self.engine_module()
        main = module['main']
        script = ROOT / 'verif/vector/engine/run.py'
        reference = ROOT / 'rtl/npu/conv/vector/vector_engine.sv'
        commands = []
        versions = {'g++': 'CXX stub version 1'}
        model = self.out / 'model'
        model.mkdir()
        (model / 'manifest.json').write_text('{}\n')
        (model / 'input.bin').write_bytes(b'input data')

        def command(args, log):
            args = list(map(str, args))
            commands.append(args)
            self.assertTrue(log.is_relative_to(self.out))
            if '--Mdir' in args:
                obj = Path(args[args.index('--Mdir') + 1])
                obj.mkdir(parents=True)
                (obj / 'Vvector_engine_dma_top').write_bytes(str(obj).encode())
            elif '-o' in args:
                Path(args[args.index('-o') + 1]).write_bytes(b'object')
            elif len(args) > 1 and args[1] == 'rcs':
                Path(args[2]).write_bytes(b'archive')
            log.write_text('VECTOR_ENGINE_DMA_PASS cases=1 outputs=1 add_cases=0 add_outputs=0 '
                           'softmax_cases=0 softmax_outputs=0\n'
                           'VECTOR_ENGINE_EQUIVALENCE_PASS cycles=10 output_ports=2\n')

        def prepare_reference(reference, current, out, *, phase='negedge'):
            path = out / 'vector_engine_reference.sv'
            path.write_text('module vector_engine_reference; endmodule\n')
            return [path], {'reference_path': str(reference)}

        def prepare_replay(source, destination):
            destination.write_bytes(b'prepared replay')
            destination.with_suffix('.json').write_text('{}\n')
            return {'replay_sha256': hashlib.sha256(destination.read_bytes()).hexdigest()}

        def output(args, **kwargs):
            self.verify(args, kwargs)
            return (f'deps: {args[-1]}\n' if '-MM' in args else
                    versions.get(Path(args[0]).name, 'tool stub version 1') + '\n')

        def execute(out, extra=()):
            argv = [str(script), '--out', str(out), '--pes', '2', '--prepared', str(self.out / 'model'),
                    '--reference-engine', str(reference), *extra]
            with patch.object(sys, 'argv', argv), \
                    patch('shutil.which', side_effect=lambda name: '/stub/' + Path(name).name), \
                    patch.dict(os.environ, CXX='g++'), \
                    patch('subprocess.check_output', side_effect=output), \
                    patch.dict(main.__globals__, command=command, prepare_reference=prepare_reference,
                               prepare_replay=prepare_replay), contextlib.redirect_stdout(io.StringIO()), \
                    contextlib.redirect_stderr(io.StringIO()):
                return main()

        def snapshot(directory):
            return {path: path.read_bytes() for path in directory.rglob('*') if path.is_file()}

        self.assertEqual(execute(self.out), 0)
        first = next(self.out.glob('run-*/summary.json')).parent
        manifest = json.loads((first / 'pe2/build.json').read_text())
        vlt = ROOT / 'verif/conv/npu/simulator.vlt'
        self.assertIn(str(vlt), manifest['sha256'])
        self.assertIn('cxx', manifest['tools'])
        self.assertIn('verilator', manifest['tools'])
        self.assertIn('verilator', manifest['build_commands'])
        original = snapshot(first)
        self.assertEqual(execute(self.out), 0)
        second = next(path.parent for path in self.out.glob('run-*/summary.json') if path.parent != first)
        self.assertNotEqual(first, second)
        self.assertEqual(snapshot(first), original)
        second_original = snapshot(second)
        with self.assertRaises(SystemExit):
            execute(self.out, ('--skip-build',))
        compile_count = sum('--Mdir' in args for args in commands)
        self.assertEqual(execute(first, ('--skip-build',)), 0)
        self.assertEqual(sum('--Mdir' in args for args in commands), compile_count)
        for path, content in original.items():
            self.assertEqual(path.read_bytes(), content)
        self.assertEqual(snapshot(second), second_original)
        replay_summary = next(first.glob('rerun-*/summary.json'))
        status = json.loads(replay_summary.read_text())
        binary = first / 'pe2/obj/Vvector_engine_dma_top'
        self.assertEqual(status['runs'][0]['executable'], str(binary))
        self.assertEqual(status['runs'][0]['executable_sha256'], hashlib.sha256(binary.read_bytes()).hexdigest())
        self.assertTrue((replay_summary.parent / 'add_replay.bin').is_file())
        self.assertTrue((replay_summary.parent / 'vector_engine_reference.sv').is_file())
        self.assertEqual(status['runtime_inputs_sha256'][str(model / 'input.bin')],
                         hashlib.sha256((model / 'input.bin').read_bytes()).hexdigest())
        command_count = len(commands)
        original_read = Path.read_bytes

        def altered_vlt(path):
            return b'changed simulator options\n' if path == vlt else original_read(path)

        with patch.object(Path, 'read_bytes', altered_vlt), self.assertRaises(RuntimeError):
            execute(first, ('--skip-build',))
        self.assertEqual(len(commands), command_count)
        versions['g++'] = 'CXX stub version 2'
        with self.assertRaises(RuntimeError):
            execute(first, ('--skip-build',))
        self.assertEqual(len(commands), command_count)
        versions['g++'] = 'CXX stub version 1'
        binary.write_bytes(b'altered binary')
        command_count = len(commands)
        with self.assertRaises(RuntimeError):
            execute(first, ('--skip-build',))
        self.assertEqual(len(commands), command_count)

    def test_source_output_is_rejected(self):
        for script in (ROOT / 'verif/vector/registers/run.py', ROOT / 'verif/vector/cosim/run.py'):
            result = subprocess.run([sys.executable, '-B', str(script), '--out', str(ROOT / 'test')],
                                    cwd=self.out, env=dict(os.environ, PYTHONDONTWRITEBYTECODE='1'),
                                    capture_output=True, text=True, timeout=20)
            self.assertNotEqual(result.returncode, 0)

    def test_register_runner_preserves_objects(self):
        original = self.out / 'obj/retained.o'
        original.parent.mkdir()
        original.write_bytes(b'retained object')
        script = ROOT / 'verif/vector/registers/run.py'

        def run(args, **kwargs):
            work = self.verify(args, kwargs)
            if '--Mdir' in args:
                obj = Path(args[args.index('--Mdir') + 1])
                obj.mkdir()
                (obj / 'Vtb_vector_engine_regs').write_bytes(b'new binary')
            return subprocess.CompletedProcess(args, 0, stdout='VECTOR_ENGINE_REGS_PASS checks=326 starts=1\n')

        with patch.object(sys, 'argv', [str(script), '--out', str(self.out)]), \
                patch('subprocess.run', side_effect=run), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(SystemExit) as result:
                runpy.run_path(str(script), run_name='__main__')
        self.assertEqual(result.exception.code, 0)
        self.assertEqual(original.read_bytes(), b'retained object')
        summaries = list(self.out.glob('run-*/summary.json'))
        self.assertEqual(len(summaries), 1)
        self.assertTrue(json.loads(summaries[0].read_text())['passed'])
        self.assertEqual(len(self.calls), 3)

    @unittest.skipUnless(shutil.which('gcc'), '需要 GCC 解析真实C头文件依赖')
    def test_cosim_build_and_replay_paths(self):
        original = self.out / 'build/obj/retained.o'
        original.parent.mkdir(parents=True)
        original.write_bytes(b'retained object')
        script = ROOT / 'verif/vector/cosim/run.py'

        def run(args, **kwargs):
            self.verify(args, kwargs)
            if '--Mdir' in args:
                obj = Path(args[args.index('--Mdir') + 1])
                obj.mkdir(parents=True)
                (obj / 'Vvector_engine_cosim_top').write_bytes(b'new binary')
            elif '-o' in args:
                Path(args[args.index('-o') + 1]).write_bytes(b'object')
            elif args[:2] == ['ar', 'rcs']:
                Path(args[2]).write_bytes(b'archive')
            text = 'VECTOR_ENGINE_C_RTL_COSIM_PASS cases=104 outputs=44918 hardware_commands=99\n'
            if '+DDR_RAND_LAT=1' in args:
                text += 'RAM random response latency enabled\n'
            if kwargs.get('stdout') not in (None, subprocess.PIPE):
                kwargs['stdout'].write(text)
            return subprocess.CompletedProcess(args, 0, stdout=text)

        def output(args, **kwargs):
            self.verify(args, kwargs)
            if args[0] == 'gcc':
                process = subprocess.Popen(args, **kwargs, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                text, error = process.communicate(timeout=20)
                self.assertEqual(process.returncode, 0, error)
                return text
            return 'Verilator test tool\n'

        def execute(out, extra=()):
            with patch.object(sys, 'argv', [str(script), '--out', str(out), *extra]), \
                    patch('subprocess.run', side_effect=run), patch('subprocess.check_output', side_effect=output), \
                    contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(SystemExit) as result:
                    runpy.run_path(str(script), run_name='__main__')
            self.assertEqual(result.exception.code, 0)

        execute(self.out)
        summary = next(self.out.glob('run-*/summary.json'))
        status = json.loads(summary.read_text())
        self.assertTrue(status['passed'])
        self.assertIn('verif/support/models/soc_axi_ram.sv', status['source_sha256'])
        self.assertTrue(any(name.startswith('rtl/common/') for name in status['source_sha256']))
        self.assertNotIn('rtl/common/pseudo_dual_port_ram.v', status['source_sha256'])
        self.assertEqual(original.read_bytes(), b'retained object')
        previous_manifest = (summary.parent / 'build/manifest.json').read_bytes()
        previous_log = (summary.parent / 'fixed.log').read_bytes()
        execute(summary.parent, ('--skip-build',))
        self.assertEqual((summary.parent / 'build/manifest.json').read_bytes(), previous_manifest)
        self.assertEqual((summary.parent / 'fixed.log').read_bytes(), previous_log)
        rerun = next(summary.parent.glob('rerun-*/summary.json'))
        self.assertTrue(json.loads(rerun.read_text())['passed'])
        execute(self.out, ('--skip-build',))
        latest_rerun = next(self.out.glob('rerun-*/summary.json'))
        self.assertTrue(json.loads(latest_rerun.read_text())['passed'])
        self.assertEqual(original.read_bytes(), b'retained object')


if __name__ == '__main__':
    unittest.main()
