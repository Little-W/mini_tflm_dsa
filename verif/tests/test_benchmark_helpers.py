#!/usr/bin/env python3
"""检查模型构建辅助工具的隔离、失败记录和依赖解析。"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/tflm/model_benchmark/support'))
import build_firmware
import build_sim
import operation_status


class BenchmarkHelperTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/verification/benchmark_helper_tests'
        parent.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)

    def test_reserved_failure_is_recorded_and_old_files_preserved(self):
        out = self.directory / 'attempt'
        out.mkdir()
        @operation_status.record_failures('failure.json', 'status.json')
        def attempt():
            operation_status.reserve_attempt(out, '.lock')
            raise RuntimeError('test failure')
        with self.assertRaises(RuntimeError):
            attempt()
        for name in ('status.json', 'failure.json'):
            record = json.loads((out / name).read_text())
            self.assertFalse(record['passed'])
            self.assertEqual(record['error_type'], 'RuntimeError')
        before = (out / 'status.json').read_bytes()
        with self.assertRaises(FileExistsError):
            attempt()
        self.assertEqual((out / 'status.json').read_bytes(), before)

    def test_subprocess_timeout_terminates_process_group(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            operation_status.run_process([sys.executable, '-c', 'import time; time.sleep(30)'],
                                         timeout=0.2, cwd=self.directory,
                                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    @unittest.skipUnless(shutil.which('gcc'), 'gcc is required')
    def test_gcc_dependency_file_with_escaped_names(self):
        source = self.directory / 'source.c'
        header = self.directory / 'a #$ name.h'
        source.write_text('#include "a #$ name.h"\nint value(void){return ANSWER;}\n')
        header.write_text('#define ANSWER 7\n')
        command = [shutil.which('gcc'), '-MMD', '-MP', '-MF', 'deps.d', '-c', source.name, '-o', 'out.o']
        subprocess.run(command, cwd=self.directory, check=True, env={**os.environ, 'TMPDIR': str(self.directory),
                       'TMP': str(self.directory), 'TEMP': str(self.directory)})
        dependencies = build_firmware.dependency_files(self.directory / 'deps.d', cwd=self.directory)
        self.assertIn(source.resolve(), dependencies)
        self.assertIn(header.resolve(), dependencies)
        (self.directory / 'bad.d').write_text('out.o: $(UNKNOWN)\n')
        with self.assertRaises(ValueError):
            build_firmware.dependency_files(self.directory / 'bad.d', cwd=self.directory)

    def test_invalid_sim_configuration_records_failure(self):
        out = self.directory / 'sim'
        with self.assertRaises(ValueError):
            build_sim.build_sim(out, jobs=0)
        for name in ('build.json', 'build_failure.json'):
            self.assertFalse(json.loads((out / name).read_text())['passed'])

    def test_sim_reuse_rejects_invalid_inputs_without_modification(self):
        missing = self.directory / 'missing'
        with self.assertRaises((FileNotFoundError, ValueError)):
            build_sim.build_sim(missing, skip=True)
        self.assertFalse(missing.exists())
        old = self.directory / 'old'
        old.mkdir()
        sentinel = old / 'sentinel'
        sentinel.write_bytes(b'unchanged')
        with self.assertRaises(ValueError):
            build_sim.build_sim(old, jobs=0, skip=True)
        self.assertEqual([p.name for p in old.iterdir()], ['sentinel'])
        self.assertEqual(sentinel.read_bytes(), b'unchanged')

    def test_missing_tool_records_firmware_failure(self):
        out = self.directory / 'firmware'
        with self.assertRaises((OSError, RuntimeError, ValueError)):
            build_firmware.build_firmware(out, '/nonexistent/riscv-none-elf-gcc', jobs=1)
        for name in ('firmware.json', 'build_failure.json'):
            self.assertFalse(json.loads((out / name).read_text())['passed'])

    def test_cache_rejects_damaged_metadata_and_objects(self):
        source = self.directory / 'source.c'
        source.write_text('int value;\n')
        obj, log, dep, meta = (self.directory / name for name in ('object.o', 'compile.log', 'deps.d', 'metadata.json'))
        obj.write_bytes(b'object')
        log.write_text('compile complete\n')
        command = ['gcc', '-MF', str(dep), '-o', str(obj), str(source)]
        record = {'object_path': str(obj), 'log_path': str(log), 'command': command,
                  'object_sha256': build_firmware.digest(obj),
                  'dependencies': {str(source.resolve()): build_firmware.digest(source)}}
        meta.write_text(json.dumps(record))
        self.assertIsNotNone(build_firmware._cache_record(meta, obj, log, source, command))
        obj.write_bytes(b'corrupted')
        self.assertIsNone(build_firmware._cache_record(meta, obj, log, source, command))
        meta.write_text('{')
        self.assertIsNone(build_firmware._cache_record(meta, obj, log, source, command))


if __name__ == '__main__':
    unittest.main()
