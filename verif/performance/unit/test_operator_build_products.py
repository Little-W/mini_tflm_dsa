"""检查仿真生成文件的清理范围和保留内容。"""
from pathlib import Path
import os
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/performance/support/gemmini_comparison'))
from unit_paths import temporary_directory
from run_storage_operators import clean_build_products, create_cleanup_authorization


class OperatorBuildProductsTest(unittest.TestCase):
    def exercise_cleanup(self, output, objects, outside, authorization):
        generated = (
            "Vtb_latest_operators__part.o", "Vtb_latest_operators__ALL.a",
            "Vtb_latest_operators__pch.h.fast.gch", "Vtb_latest_operators__part.cpp",
            "Vtb_latest_operators.h", "Vtb_latest_operators__part.d",
            "Vtb_latest_operators.mk", "verilated.o", "verilated_threads.d",
        )
        preserved = ("Vtb_latest_operators", "build.json", "compile.log",
                     "unrelated.cpp", "Vtb_latest_operators__verFiles.dat")
        for name in generated + preserved:
            (objects / name).write_text(name)
        (outside / "Vtb_latest_operators__external.cpp").write_text("external")
        (objects / "Vtb_latest_operators__link.cpp").symlink_to(
            outside / "Vtb_latest_operators__external.cpp")
        (objects / "nested").symlink_to(outside, target_is_directory=True)
        result = clean_build_products(output, authorization)
        self.assertEqual(result["files_removed"], len(generated))
        self.assertEqual(result["bytes_removed"], sum(len(name) for name in generated))
        for name in generated:
            self.assertFalse((objects / name).exists())
        for name in preserved:
            self.assertEqual((objects / name).read_text(), name)
        self.assertTrue((objects / "Vtb_latest_operators__link.cpp").is_symlink())
        self.assertEqual((outside / "Vtb_latest_operators__external.cpp").read_text(), "external")
        self.assertEqual(clean_build_products(output, authorization)["files_removed"], 0)

    def test_only_named_generated_files_are_removed(self):
        with temporary_directory() as temporary:
            root = Path(temporary)
            output = root / "result"
            objects = output / "sim" / "obj"
            outside = root / "outside"
            outside.mkdir()
            authorization = create_cleanup_authorization(output)
            self.addCleanup(os.close, authorization['fd'])
            self.exercise_cleanup(output, objects, outside, authorization)

    def test_separate_object_directory_preserves_path_limits(self):
        with temporary_directory() as temporary:
            root = Path(temporary)
            output = root / "result"
            (output / "sim").mkdir(parents=True)
            objects = root / "temporary_objects"
            outside = root / "outside"
            outside.mkdir()
            authorization = create_cleanup_authorization(output, objects)
            self.addCleanup(os.close, authorization['fd'])
            self.exercise_cleanup(output, objects, outside, authorization)

    def test_parent_directory_is_rejected(self):
        with temporary_directory() as temporary:
            output = Path(temporary) / "result"
            (output / "sim").mkdir(parents=True)
            (output / "sim" / "obj").symlink_to(output, target_is_directory=True)
            binary = output / "Vtb_latest_operators"
            binary.write_text("simulator")
            self.assertTrue(clean_build_products(output)['skipped'])
            self.assertEqual(binary.read_text(), "simulator")

    def test_external_and_dangling_object_links_are_rejected(self):
        with temporary_directory() as temporary:
            output = Path(temporary) / "result"
            (output / "sim").mkdir(parents=True)
            link = output / "sim/obj"
            for target in (Path('/'), Path(temporary) / 'missing'):
                with self.subTest(target=target):
                    link.symlink_to(target, target_is_directory=True)
                    self.assertTrue(clean_build_products(output)['skipped'])
                    link.unlink()

    def test_external_output_and_sim_directory_are_rejected(self):
        with self.assertRaises(ValueError):
            clean_build_products(Path('/'))
        with self.assertRaises(ValueError):
            clean_build_products(ROOT / 'build')
        with temporary_directory() as temporary:
            output = Path(temporary) / 'result'
            output.mkdir()
            (output / 'sim').symlink_to('/', target_is_directory=True)
            with self.assertRaises(ValueError):
                clean_build_products(output)

    def test_replaced_object_link_is_rejected(self):
        with temporary_directory() as temporary:
            root = Path(temporary)
            output = root / 'result'
            (output / 'sim').mkdir(parents=True)
            first, second = root / 'first', root / 'second'
            second.mkdir()
            name = 'Vtb_latest_operators__part.o'
            authorization = create_cleanup_authorization(output, first)
            self.addCleanup(os.close, authorization['fd'])
            (first / name).write_text('first'); (second / name).write_text('second')
            link = output / 'sim/obj'
            link.unlink()
            link.symlink_to(second, target_is_directory=True)
            with self.assertRaises(ValueError):
                clean_build_products(output, authorization)
            self.assertEqual((first / name).read_text(), 'first')
            self.assertEqual((second / name).read_text(), 'second')

    def test_existing_build_directory_is_not_authorized(self):
        with temporary_directory() as temporary:
            root = Path(temporary)
            output = root / 'result'
            (output / 'sim').mkdir(parents=True)
            other = root / 'other_run'
            other.mkdir()
            artifact = other / 'Vtb_latest_operators__part.o'
            artifact.write_text('preserve')
            (output / 'sim/obj').symlink_to(other, target_is_directory=True)
            self.assertTrue(clean_build_products(output)['skipped'])
            with self.assertRaises(FileExistsError):
                create_cleanup_authorization(output)
            self.assertEqual(artifact.read_text(), 'preserve')

    def test_explicit_existing_target_is_not_overwritten(self):
        with temporary_directory() as temporary:
            root = Path(temporary)
            target = root / 'existing'
            target.mkdir()
            artifact = target / 'Vtb_latest_operators__part.o'
            artifact.write_text('preserve')
            with self.assertRaises(FileExistsError):
                create_cleanup_authorization(root / 'result', target)
            self.assertEqual(artifact.read_text(), 'preserve')


if __name__ == "__main__":
    unittest.main()
