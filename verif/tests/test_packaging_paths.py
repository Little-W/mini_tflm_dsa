#!/usr/bin/env python3
"""Verify source handoff inputs and revision-aware verification exports."""
from contextlib import contextmanager
import functools
import gzip
import importlib.util
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True


def load(name, relative):
    spec = importlib.util.spec_from_file_location(name, ROOT/relative)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PACKAGE = load('simulation_handoff_paths', 'scripts/packaging/package_simulation_handoff.py')
EXPORTS = [load('checkpoint_paths', 'scripts/fpga/export_checkpoint.py'),
           load('remote_bundle_paths', 'scripts/fpga/export_remote_bundle.py')]


class PackagingPathTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT/'build/verification/unit/packaging_paths'
        parent.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)

    def file(self, relative, data=b'input\n'):
        path = self.directory/relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def test_verification_tree_keeps_fixed_inputs(self):
        source = self.directory/'verification'
        payloads = {'reference_inputs/vector.bin': b'\x00\x01\xff',
                    'support/reference_sources/data/objects/source.gz': gzip.compress(b'original source', mtime=0)}
        for name, data in payloads.items():
            self.file('verification/'+name, data)
        destination = self.directory/'delivery'
        PACKAGE.source_tree(source, destination, keep_input_suffixes={'.bin', '.gz'})
        for name, expected in payloads.items():
            self.assertEqual((destination/name).read_bytes(), expected)

    def test_source_tree_excludes_generated_objects(self):
        for name in ('obj/generated.cpp', 'obj_dir/cache.cpp', 'csrc/generated.c', 'tmp/work.txt', 'object.o'):
            self.file('verification/'+name)
        self.file('verification/run.py')
        destination = self.directory/'delivery'
        PACKAGE.source_tree(self.directory/'verification', destination, keep_input_suffixes={'.bin', '.gz'})
        self.assertEqual([path.relative_to(destination).as_posix() for path in destination.rglob('*') if path.is_file()], ['run.py'])

    def test_fixed_input_option_still_excludes_elf(self):
        self.file('verification/program.bin', b'\x7fELFcompiled executable')
        self.file('verification/vector.bin', b'fixed input')
        destination = self.directory/'delivery'
        PACKAGE.source_tree(self.directory/'verification', destination, keep_input_suffixes={'.bin'})
        self.assertFalse((destination/'program.bin').exists())
        self.assertEqual((destination/'vector.bin').read_bytes(), b'fixed input')

    def test_general_source_tree_retains_default_filters(self):
        self.file('source/input.bin')
        self.file('source/archive.gz')
        self.file('source/module.sv')
        destination = self.directory/'delivery'
        PACKAGE.source_tree(self.directory/'source', destination)
        self.assertTrue((destination/'module.sv').is_file())
        self.assertFalse((destination/'input.bin').exists())
        self.assertFalse((destination/'archive.gz').exists())

    def source_project(self):
        project = self.directory/'project'
        directories = ['rtl', 'picorv32', 'include', 'config', 'scripts', 'docs', 'asic',
                       'veri/env', 'veri/interface', 'veri/uvc', 'veri/test', 'veri/flist',
                       'veri/soc_csrc', 'veri/tools', 'veri/top_regression', 'veri/pcr_model',
                       'veri/sim', 'veri/tb/sram', 'drivers/tflm/inc', 'drivers/tflm/src',
                       'drivers/tflm/NMSIS/Core', 'drivers/tflm/NMSIS/NN',
                       'drivers/tflm/tflm/tflite-micro']
        for directory in directories:
            (project/directory).mkdir(parents=True, exist_ok=True)
        for name in ('README.md', 'Makefile', 'config/npu.mk',
                     'drivers/tflm/select_model.py', 'drivers/tflm/model_selection.mk',
                     'drivers/tflm/README.md', 'drivers/tflm/models/example.tflite',
                     'fpga/vivado/tflm_ai_dsa_soc/README.md', 'verif/support/reference_sources.py'):
            self.file('project/'+name)
        self.file('project/veri/python_model/validation/summary.json', b'{"passed":true}')
        self.file('project/verif/reference_inputs/vector.bin', b'fixed input')
        self.file('project/verif/support/reference_sources/data/objects/source.gz', gzip.compress(b'source', mtime=0))
        return project

    @contextmanager
    def staged_project(self):
        project = self.source_project()
        destination = self.directory/'delivery'
        def git_output(command, **kwargs):
            return 'a'*40+'\n' if command[1]=='rev-parse' else ''
        with patch.object(PACKAGE, 'ROOT', project), patch.object(PACKAGE, 'PM', project/'veri/python_model'), \
                patch.object(PACKAGE.subprocess, 'check_output', side_effect=git_output):
            PACKAGE.stage(destination)
        yield project, destination

    def test_stage_includes_current_verification_and_configuration(self):
        with self.staged_project() as (project, destination):
            self.assertFalse((project/'test').exists())
            self.assertFalse((destination/'test').exists())
            self.assertTrue((destination/'config/npu.mk').is_file())
            self.assertTrue((destination/'verif/support/reference_sources.py').is_file())
            self.assertEqual((destination/'verif/reference_inputs/vector.bin').read_bytes(), b'fixed input')

    def test_final_archive_contains_fixed_verification_inputs(self):
        with self.staged_project() as (_, destination):
            PACKAGE.finalize(destination)
            with zipfile.ZipFile(destination.with_suffix('.zip')) as archive:
                prefix=destination.name+'/'
                self.assertEqual(archive.read(prefix+'verif/reference_inputs/vector.bin'), b'fixed input')
                self.assertEqual(gzip.decompress(archive.read(prefix+'verif/support/reference_sources/data/objects/source.gz')), b'source')
                self.assertIn(prefix+'config/npu.mk', archive.namelist())

    def make_output(self, *arguments):
        temporary=self.directory/'tmp'
        temporary.mkdir(exist_ok=True)
        environment={**os.environ, 'TMPDIR':str(temporary), 'TMP':str(temporary),
                     'TEMP':str(temporary), 'PYTHONDONTWRITEBYTECODE':'1'}
        return subprocess.check_output(['make', '--no-print-directory', *arguments], cwd=ROOT,
                                       env=environment, text=True, stderr=subprocess.PIPE)

    def test_make_unit_inputs_exist_after_migration(self):
        rule=('.PHONY: verification-input-audit\nverification-input-audit:\n'
              '\t@printf "%s\\n" $(SRCS_npu_top) $(SRCS_axi_dual_block_dma) '
              '$(SRCS_axi_block_dma_arbiter) $(SRCS_ps_buffer)\n')
        inputs=self.make_output('-s', '--eval', rule, 'verification-input-audit').splitlines()
        self.assertGreater(len(inputs), 20)
        for source in inputs:
            with self.subTest(source=source):
                path=Path(source)
                path=path if path.is_absolute() else ROOT/path
                self.assertTrue(path.is_file(), str(path))
                self.assertFalse(path.is_relative_to(ROOT/'test'))

    def test_capacity_make_target_discovers_migrated_tests(self):
        command=self.make_output('-n', 'capacity-test').strip()
        arguments=shlex.split(command)
        directory=Path(arguments[arguments.index('-s')+1])
        self.assertTrue(directory.is_dir())
        self.assertTrue(directory.is_relative_to(ROOT/'verif'))
        self.assertGreater(len(list(directory.glob('test_*.py'))), 0)

    def git(self, repo, *arguments):
        return subprocess.check_output(['git', '-C', str(repo), *arguments], text=True,
                                       stderr=subprocess.PIPE).strip()

    def referenced_project(self, location):
        repo=self.directory/'git_source'
        repo.mkdir()
        self.git(repo, 'init', '--quiet')
        self.git(repo, 'config', 'user.name', 'Verification Export')
        self.git(repo, 'config', 'user.email', 'export@example.invalid')
        (repo/'README.md').write_text('source\n')
        self.git(repo, 'add', '.')
        self.git(repo, 'commit', '--quiet', '-m', 'Source')
        previous=self.git(repo, 'rev-parse', 'HEAD')
        path=repo/location/'reference.py'
        path.parent.mkdir(parents=True)
        path.write_text('REFERENCE = '+repr(previous)+'\n')
        self.git(repo, 'add', '.')
        self.git(repo, 'commit', '--quiet', '-m', 'Reference')
        return repo, previous, self.git(repo, 'rev-parse', 'HEAD')

    def check_export_reference(self, location):
        repo, previous, revision=self.referenced_project(location)
        for module in EXPORTS:
            with self.subTest(module=module.__name__), patch.object(module, 'ROOT', repo), \
                    patch.object(module, 'git', functools.partial(module.git, directory=repo)):
                self.assertIn(previous, module.referenced_commits(revision))

    def test_export_reads_current_verification_references(self):
        self.check_export_reference('verif/support')

    def test_export_preserves_historical_test_references(self):
        self.check_export_reference('test/support')


if __name__=='__main__':
    unittest.main()
