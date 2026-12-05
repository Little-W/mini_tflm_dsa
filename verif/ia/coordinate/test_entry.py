"""检查VCS容器与模拟器启动参数。"""
import importlib.util
from pathlib import Path
import unittest

HERE=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('ia_coordinate_runner',HERE/'run.py')
runner=importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class EntryTests(unittest.TestCase):
    def test_compiler_uses_shared_launcher_and_argument_array(self):
        command=runner.launcher_command('/opt/vcs home',['echo','value with spaces'])
        self.assertEqual(command[:3],['/bin/bash',str(runner.ROOT/'veri/sim/run_simv_lxc.sh'),'/bin/bash'])
        self.assertEqual(command[-3:],['/opt/vcs home','echo','value with spaces'])
        self.assertEqual(command[4],'export VCS_HOME="$1"; shift; exec "$@"')

    def test_simv_uses_shared_launcher(self):
        command=runner.simulation_command('/tmp/path with spaces/simv')
        self.assertEqual(command,['/bin/bash',str(runner.ROOT/'veri/sim/run_simv_lxc.sh'),
                                  '/tmp/path with spaces/simv'])


if __name__=='__main__':
    unittest.main()
