import hashlib
import importlib.util
import io
import os
import pathlib
import subprocess
import tarfile
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("tap_update", ROOT / "scripts/prepare-tap-update.py")
tap_update = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tap_update)
version_spec = importlib.util.spec_from_file_location("read_version", ROOT / "scripts/read-version.py")
version_module = importlib.util.module_from_spec(version_spec)
version_spec.loader.exec_module(version_module)

FORMULA = '''class Macbay < Formula
  desc "macOS storage externalizer"
  homepage "https://github.com/Mildbit-Studio/macbay"
  url "https://github.com/Mildbit-Studio/macbay/archive/refs/tags/v1.8.0.tar.gz"
  sha256 "old"
  license "MIT"
  depends_on xcode: ["15.0", :build]
  def install
    system "swift", "build", "--disable-sandbox", "-c", "release"
    bin.install ".build/release/mb"
    bin.install_symlink "mb" => "macbay"
  end
  test do
    if build.head?
      assert_match(/\\d+\\.\\d+\\.\\d+(-dev)?/, shell_output("#{bin}/mb --version"))
      assert_match(/\\d+\\.\\d+\\.\\d+(-dev)?/, shell_output("#{bin}/macbay --version"))
    else
      assert_match "1.8.0", shell_output("#{bin}/mb --version")
      assert_match "1.8.0", shell_output("#{bin}/macbay --version")
    end
  end
end
'''


class ReleasePreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.archive = pathlib.Path(self.temp.name) / "source.tar.gz"
        contents = b'public enum MacBayVersion { public static let current = "1.10.0" }'
        with tarfile.open(self.archive, "w:gz") as archive:
            member = tarfile.TarInfo("macbay-commit/Sources/MacBayKit/MacBayVersion.swift")
            member.size = len(contents)
            archive.addfile(member, io.BytesIO(contents))

    def tearDown(self):
        self.temp.cleanup()

    def test_formula_uses_verified_commit_checksum_and_both_version_tests(self):
        result, checksum = tap_update.prepare(FORMULA, "1.10.0", "a" * 40, self.archive)
        self.assertIn("/archive/" + "a" * 40 + ".tar.gz", result)
        self.assertEqual(checksum, hashlib.sha256(self.archive.read_bytes()).hexdigest())
        self.assertIn('version "1.10.0"', result)
        self.assertEqual(result.count('assert_match "1.10.0"'), 2)
        self.assertIn('"--product", "mb"', result)
        self.assertIn("--show-bin-path", result)
        self.assertIn('bin.install_symlink "mb" => "macbay"', result)

    def test_rerun_is_idempotent(self):
        first, _ = tap_update.prepare(FORMULA, "1.10.0", "a" * 40, self.archive)
        second, _ = tap_update.prepare(first, "1.10.0", "a" * 40, self.archive)
        self.assertEqual(first, second)
        self.assertEqual(second.count("binary_dir ="), 1)

    def test_mismatched_archive_version_and_unexpected_layout_are_rejected(self):
        for formula, version, commit in [
            (FORMULA, "1.11.0", "a" * 40),
            (FORMULA, "1.10.0-dev", "a" * 40),
            (FORMULA, "1.10.0", "../main"),
            (FORMULA.replace('  sha256 "old"', ""), "1.10.0", "a" * 40),
        ]:
            with self.assertRaises(ValueError):
                tap_update.prepare(formula, version, commit, self.archive)

    def test_distribution_cannot_start_without_signing_credentials(self):
        environment = {key: value for key, value in os.environ.items() if not key.startswith("MACBAY_")}
        result = subprocess.run(["bash", "scripts/build-app.sh", "--distribution"], cwd=ROOT,
                                env=environment, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Developer ID Application", result.stderr)
        self.assertNotIn("Building", result.stdout)

    def test_distribution_cannot_start_without_notarization_credentials(self):
        environment = {key: value for key, value in os.environ.items() if not key.startswith("MACBAY_")}
        environment["MACBAY_SIGNING_IDENTITY"] = "test"
        result = subprocess.run(["bash", "scripts/build-app.sh", "--distribution"], cwd=ROOT,
                                env=environment, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Missing notarization setting", result.stderr)
        self.assertNotIn("Building", result.stdout)

    def test_tap_formula_is_trusted_before_homebrew_loads_it(self):
        workflow = (ROOT / ".github/workflows/release.yml").read_text()
        steps = [workflow.index(command + " thingk0/tap") for command in (
            "brew tap", "brew trust --formula", "brew audit --strict", "brew install --build-from-source", "brew test")]
        self.assertEqual(steps, sorted(steps))

    def test_version_reader_rejects_non_release_values(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            path = root / "Sources/MacBayKit/MacBayVersion.swift"
            path.parent.mkdir(parents=True)
            path.write_text('public static let current = "1.10.0-dev"')
            with self.assertRaises(ValueError):
                version_module.read_version(root)


if __name__ == "__main__":
    unittest.main()
