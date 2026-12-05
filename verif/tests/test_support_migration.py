#!/usr/bin/env python3
"""Check shared verification support and historical source locations."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
from verif.support import driver_test_paths, reference_sources, rtl_reference
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import tool_environment


class SupportMigrationTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT/'build/verification/unit/support_migration'
        parent.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        environment = patch.dict(os.environ, tool_environment(self.directory))
        environment.start()
        self.addCleanup(environment.stop)
        self.repo = self.directory/'repo'
        self.repo.mkdir()
        self.git('init', '--quiet')
        self.git('config', 'user.name', 'Verification Support')
        self.git('config', 'user.email', 'support@example.invalid')

    def git(self, *arguments):
        return subprocess.check_output(['git', '-C', str(self.repo), *arguments],
                                       text=True, stderr=subprocess.PIPE).strip()

    def commit(self, files):
        for relative, content in files.items():
            path = self.repo/relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
        self.git('add', '-A')
        self.git('commit', '--quiet', '-m', 'Source locations')
        return self.git('rev-parse', 'HEAD')

    def old_revision(self):
        files = {previous: ('# '+previous+'\n').encode()
                 for previous in reference_sources.HISTORICAL_PATHS.values()}
        return self.commit(files), files

    def new_revision(self):
        files = {current: ('# '+current+'\n').encode()
                 for current in reference_sources.HISTORICAL_PATHS}
        return self.commit(files), files

    def test_modules_load_from_support(self):
        for module in (driver_test_paths, reference_sources, rtl_reference):
            self.assertEqual(Path(module.__file__).resolve().parent, ROOT/'verif/support')
        self.assertEqual(rtl_reference.ROOT, ROOT)

    def test_driver_output_and_temporary_paths(self):
        output = self.directory/'repo/build/driver'
        selected, environment = driver_test_paths.prepare_output(self.repo, output, 'unit')
        self.assertEqual(selected, output.resolve())
        self.assertEqual(environment['PYTHONDONTWRITEBYTECODE'], '1')
        for variable in ('TMPDIR', 'TMP', 'TEMP'):
            self.assertEqual(Path(environment[variable]), output/'tmp')

    def test_driver_output_rejects_source_directory(self):
        with self.assertRaises(ValueError):
            driver_test_paths.prepare_output(self.repo, self.repo/'verif', 'unit')

    def test_driver_output_rejects_nonempty_directory(self):
        output = self.repo/'build/nonempty'
        output.mkdir(parents=True)
        (output/'input.txt').write_text('input\n')
        with self.assertRaises(FileExistsError):
            driver_test_paths.prepare_output(self.repo, output, 'unit')

    def test_current_rtl_groups_resolve_from_repository(self):
        source = rtl_reference.current_rtl_path('rtl/common/add_equal.sv')
        text = rtl_reference.read_current_source(source)
        self.assertIn('module add_equal', text)
        self.assertIn('module add_equal_bit', text)

    def test_git_reads_previous_support_paths(self):
        revision, files = self.old_revision()
        for current, previous in reference_sources.HISTORICAL_PATHS.items():
            with self.subTest(path=current):
                self.assertEqual(reference_sources.read_reference_file(self.repo, revision, current), files[previous])
                self.assertEqual(rtl_reference.read_rtl_source(f'{revision}:{current}', cwd=self.repo), files[previous])
                self.assertEqual(rtl_reference.historical_rtl_path(current, revision, root=self.repo), Path(previous))

    def test_git_reads_current_support_paths_from_previous_names(self):
        revision, files = self.new_revision()
        for current, previous in reference_sources.HISTORICAL_PATHS.items():
            with self.subTest(path=previous):
                self.assertEqual(reference_sources.read_reference_file(self.repo, revision, previous), files[current])
                self.assertEqual(rtl_reference.read_rtl_source(f'{revision}:{previous}', cwd=self.repo), files[current])

    def test_exact_git_path_has_priority(self):
        _, old_files = self.old_revision()
        revision, new_files = self.new_revision()
        for relative, expected in {**old_files, **new_files}.items():
            self.assertEqual(reference_sources.read_reference_file(self.repo, revision, relative), expected)
            self.assertEqual(rtl_reference.read_rtl_source(f'{revision}:{relative}', cwd=self.repo), expected)

    def archived(self, revision, files):
        archive = self.directory/'references'
        reference_sources.export_archive(self.repo, {'references': {revision: list(files)}}, archive)
        delivery = self.directory/'delivery'
        delivery.mkdir()
        return archive, delivery

    def test_archive_reads_previous_support_paths(self):
        revision, files = self.old_revision()
        archive, delivery = self.archived(revision, files)
        for current, previous in reference_sources.HISTORICAL_PATHS.items():
            self.assertEqual(reference_sources.read_reference_file(delivery, revision, current,
                             archive_root=archive), files[previous])

    def test_archive_reads_current_support_paths_from_previous_names(self):
        revision, files = self.new_revision()
        archive, delivery = self.archived(revision, files)
        for current, previous in reference_sources.HISTORICAL_PATHS.items():
            self.assertEqual(reference_sources.read_reference_file(delivery, revision, previous,
                             archive_root=archive), files[current])

    def test_exact_archive_path_has_priority(self):
        _, old_files = self.old_revision()
        revision, new_files = self.new_revision()
        files = {**old_files, **new_files}
        archive, delivery = self.archived(revision, files)
        for relative, expected in files.items():
            self.assertEqual(reference_sources.read_reference_file(delivery, revision, relative,
                             archive_root=archive), expected)

    def test_portable_loader_uses_support_archive(self):
        revision, files = self.old_revision()
        archive, delivery = self.archived(revision, files)
        support = delivery/'verif/support'
        support.mkdir(parents=True)
        shutil.copy2(reference_sources.__file__, support/'reference_sources.py')
        shutil.copytree(archive, support/'reference_sources/data')
        environment = dict(os.environ)
        environment.pop(reference_sources.ARCHIVE_ENV, None)
        command = ('import sys;sys.path.insert(0,sys.argv[1]);'
                   'from verif.support.reference_sources import read_reference_file;'
                   'sys.stdout.buffer.write(read_reference_file(sys.argv[1],sys.argv[2],'
                   '"verif/support/driver_test_paths.py"))')
        result = subprocess.check_output([sys.executable, '-B', '-c', command, str(delivery), revision],
                                         cwd=self.directory, env=environment)
        self.assertEqual(result, files['test/driver_test_paths.py'])

    def test_bundled_archive_verifies(self):
        summary = reference_sources.verify_archive(reference_sources.DEFAULT_ARCHIVE)
        self.assertGreater(summary['present_files'], 0)

    def test_unknown_support_path_is_not_substituted(self):
        revision, _ = self.old_revision()
        with self.assertRaises(FileNotFoundError):
            reference_sources.read_reference_file(self.repo, revision, 'verif/support/unknown.py')


if __name__ == '__main__':
    unittest.main()
