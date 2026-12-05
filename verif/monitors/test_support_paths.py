import shutil
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class ObserverPathsTest(unittest.TestCase):
    def test_snapshot_observer_precedence(self):
        from verif.vector.s16.run import observers

        work = ROOT / 'build/verification/support_migration/tmp'
        work.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=work) as temporary:
            root = Path(temporary)
            for name in ('memory/regfile.v', 'logic/onehot_check.sv', 'compare/add_equal.sv',
                         'arithmetic/parallel_prefix_add.sv', 'compare/unsigned_compare.sv'):
                target = root / 'rtl/common' / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / 'rtl/common' / name, target)
            source = root / 'rtl/dummy.sv'
            source.write_text('module migration_dummy; endmodule\n')
            old = root / 'test/monitors/migration_dummy_observer.sv'
            new = root / 'verif/monitors/support/migration_dummy_observer.sv'
            old.parent.mkdir(parents=True)
            old.write_text('module migration_dummy_observer; endmodule\n')
            self.assertIn(old, observers([source], root))
            new.parent.mkdir(parents=True)
            new.write_text('module migration_dummy_observer; endmodule\n')
            selected = observers([source], root)
            self.assertIn(new, selected)
            self.assertNotIn(old, selected)


if __name__ == '__main__':
    unittest.main()
