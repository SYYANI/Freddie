"""Offline regression tests for the model preparation used by CI and scripts/build."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "prepare-babeldoc-model"


class PrepareModelTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="readpaper-model-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.tools = self.root / "tools"
        self.models = self.root / "Vendor/Models"
        self.tools.mkdir()
        self.models.mkdir(parents=True)
        # The compiler stand-in writes into the models directory, records its
        # arguments, and must never be asked to re-pin the compiled files.
        self.compiler = self.tools / "compile_layout_model.py"
        self.compiler.write_text('''import pathlib, sys
root = pathlib.Path(__file__).resolve().parents[1]
assert "--update-manifest" not in sys.argv
if (root / "reject-compiled").exists():
    sys.exit("compiled model does not match the pinned files")
(root / "Vendor/Models/compiled.mlmodelc").mkdir()
(root / "compile-arguments").write_text(" ".join(sys.argv[1:]))
''')
        (self.tools / "verify_model_vendor.py").write_text('''import pathlib, sys
root = pathlib.Path(__file__).resolve().parents[1]
sys.exit(0 if (root / "Vendor/Models/compiled.mlmodelc").is_dir() else 1)
''')

    def prepare(self):
        return subprocess.run([sys.executable, str(SCRIPT), str(self.root)],
                              capture_output=True, text=True)

    def test_compiles_against_the_pinned_files(self):
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.models / "compiled.mlmodelc").is_dir())
        arguments = (self.root / "compile-arguments").read_text()
        self.assertEqual(arguments, f"--root {self.root.resolve()}")

    def test_read_only_models_directory_is_made_writable(self):
        source = self.models / "source.mlpackage/Data"
        source.mkdir(parents=True)
        (source / "model.mlmodel").write_bytes(b"model")
        for path in (source / "model.mlmodel", source, source.parent, self.models):
            path.chmod(0o555)
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.models / "compiled.mlmodelc").is_dir())
        self.assertTrue((source / "model.mlmodel").stat().st_mode & 0o200)
        self.assertEqual((source / "model.mlmodel").read_bytes(), b"model")

    def test_verified_model_is_reused_without_compiling(self):
        (self.models / "compiled.mlmodelc").mkdir()
        self.compiler.unlink()
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("already verified", result.stdout)

    def test_compiled_hash_failure_is_not_swallowed(self):
        (self.root / "reject-compiled").touch()
        result = self.prepare()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("compiled model does not match the pinned files", result.stderr)
        self.assertFalse((self.models / "compiled.mlmodelc").exists())


if __name__ == "__main__":
    unittest.main()
