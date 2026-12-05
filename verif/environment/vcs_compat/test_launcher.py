import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from run_real_vcs import select_compiler


ROOT = Path(__file__).resolve().parents[3]
LAUNCHER = ROOT / "veri/sim/run_simv_lxc.sh"


class LauncherTest(unittest.TestCase):
    def setUp(self):
        parent = ROOT / "build/vcs_compat_tests"
        parent.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(prefix="case space ", dir=parent)
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.bin = self.work / "bin"
        self.bin.mkdir()
        self.result = self.work / "result.json"
        self.simv = self.work / "simv space"
        self.simv.write_text(
            "#!/usr/bin/python3\nimport json,os,sys\n"
            "open(os.environ['RESULT'], 'w').write(json.dumps("
            "[sys.argv[1:],os.getcwd(),*[os.environ.get(k) for k in "
            "('TMPDIR','TMP','TEMP','PYTHONDONTWRITEBYTECODE','PYTHONOPTIMIZE')]]))\n"
        )
        self.simv.chmod(0o755)
        sudo = self.bin / "sudo"
        sudo.write_text(
            "#!/usr/bin/python3\nimport json,os,subprocess,sys\n"
            "assert sys.argv[1]=='-n'\n"
            "a=sys.argv[2:]\n"
            "if a[0]=='lxc-info': print('State: '+os.environ.get('TEST_STATE','RUNNING'))\n"
            "elif a[0]=='lxc-start': open(os.environ['START_LOG'],'w').write(json.dumps(a))\n"
            "elif a[0]=='lxc-attach':\n"
            " env=dict(os.environ)\n"
            " for k in ('TMPDIR','TMP','TEMP','PYTHONDONTWRITEBYTECODE','PYTHONOPTIMIZE'): env.pop(k,None)\n"
            " sys.exit(subprocess.call(['/bin/bash','-c',a[-1]],env=env))\n"
            "else: sys.exit(90)\n"
        )
        sudo.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                        TMPDIR=str(self.work / "temp space"), RESULT=str(self.result),
                        START_LOG=str(self.work / "start.json"),
                        PYTHONDONTWRITEBYTECODE='0', PYTHONOPTIMIZE='2')

    def run_launcher(self, vcs, *args, cwd=None, **env):
        return subprocess.run([str(LAUNCHER), str(self.simv), *args], cwd=cwd or self.work,
                              env=dict(self.env, VCS=vcs, **env), text=True, capture_output=True)

    def test_native_and_container_preserve_arguments_and_temporary_directory(self):
        arguments = ["", "two words", "quote'and$()", "line\nbreak"]
        for vcs in ("/bin/true", "/nonexistent/vcs"):
            with self.subTest(vcs=vcs):
                result = self.run_launcher(vcs, *arguments)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(self.result.read_text()),
                                 [arguments, str(self.work), *([self.env['TMPDIR']] * 3), '1', '0'])

    def test_container_no_arguments(self):
        result = self.run_launcher("/nonexistent/vcs")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.result.read_text())[0], [])

    def test_stopped_container_is_started(self):
        result = self.run_launcher("/nonexistent/vcs", TEST_STATE="STOPPED")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.work / "start.json").read_text()),
                         ['lxc-start', '-n', 'almalinux8', '-d'])
        self.assertTrue(self.result.exists())

    def test_temporary_directory_outside_build_is_rejected(self):
        self.env['TMPDIR'] = '/tmp'
        result = self.run_launcher('/bin/true')
        self.assertEqual(result.returncode, 2)
        self.assertFalse(self.result.exists())

    def test_source_working_directory_is_rejected(self):
        for vcs in ('/bin/true', '/nonexistent/vcs'):
            with self.subTest(vcs=vcs):
                result = self.run_launcher(vcs, cwd=ROOT / 'veri/sim')
                self.assertEqual(result.returncode, 2)
                self.assertIn('Working directory must be inside', result.stderr)
                self.assertFalse(self.result.exists())
                self.assertFalse((self.work / 'start.json').exists())


class CompilerSelectionTest(unittest.TestCase):
    def test_native_compiler_keeps_selected_path(self):
        self.assertEqual(select_compiler('/local/vcs', True, '/other/vcs'), '/local/vcs')

    def test_wrapper_requires_explicit_container_compiler(self):
        with self.assertRaises(ValueError):
            select_compiler('/custom/wrapper', False, None)
        self.assertEqual(select_compiler('/custom/wrapper', False, '/inside/custom vcs'),
                         '/inside/custom vcs')


if __name__ == '__main__':
    unittest.main()
