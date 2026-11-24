#!/usr/bin/env python3
"""Prepare a Homebrew formula from a verified immutable MacBay source archive."""
import argparse
import hashlib
import pathlib
import re
import tarfile


def prepare(formula: str, version: str, commit: str, archive: pathlib.Path) -> tuple[str, str]:
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version):
        raise ValueError("Expected a stable semantic version.")
    if not re.fullmatch(r"(?:[0-9a-f]{40}|[0-9a-f]{64})", commit):
        raise ValueError("Expected a full immutable commit SHA.")
    with tarfile.open(archive, "r:gz") as source:
        members = [entry for entry in source.getmembers()
                   if entry.name.endswith("/Sources/MacBayKit/MacBayVersion.swift")]
        if len(members) != 1 or not members[0].isfile() or members[0].size > 32768:
            raise ValueError("Archive does not contain one valid MacBay version source.")
        contents = source.extractfile(members[0]).read().decode()
        match = re.search(r'public static let current = "([^"]+)"', contents)
        if not match or match[1] != version:
            raise ValueError("The release and archived CLI versions disagree.")
    digest_hash = hashlib.sha256()
    with archive.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest_hash.update(block)
    digest = digest_hash.hexdigest()
    url = f"https://github.com/Mildbit-Studio/macbay/archive/{commit}.tar.gz"
    replacements = [
        (r'^  url "[^"]+"$', f'  url "{url}"'),
        (r'^  sha256 "[^"]+"$', f'  sha256 "{digest}"'),
        (r'^  depends_on xcode: .*$', '  depends_on xcode: ["15.3", :build]'),
        (r'^    system "swift", "build".*$', '    system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "mb"'),
    ]
    result = formula
    for pattern, replacement in replacements:
        result, count = re.subn(pattern, replacement, result, flags=re.MULTILINE)
        if count != 1:
            raise ValueError("Unexpected formula layout; refusing a partial edit: " + pattern)
    if re.search(r'^  version "[^"]+"$', result, flags=re.MULTILINE):
        result = re.sub(r'^  version "[^"]+"$', f'  version "{version}"', result, flags=re.MULTILINE)
    else:
        result = result.replace(f'  url "{url}"', f'  url "{url}"\n  version "{version}"', 1)
    # SwiftPM 5.x and Swift Build 6.x use different product locations.
    result, count = re.subn(r'^    bin\.install .*$',
        '    binary_dir = Utils.safe_popen_read("swift", "build", "-c", "release", "--show-bin-path").strip\n'
        '    bin.install "#{binary_dir}/mb"', result, flags=re.MULTILINE)
    if count != 1:
        raise ValueError("Expected one CLI install line.")
    result = re.sub(r'(?m)^(    binary_dir = .*\n)\1', r'\1', result)
    result, count = re.subn(r'^      assert_match "[^"]+", shell_output\("#\{bin\}/(mb|macbay) --version"\)$',
        lambda match: f'      assert_match "{version}", shell_output("#{{bin}}/{match[1]} --version")',
        result, flags=re.MULTILINE)
    if count != 2:
        raise ValueError("Expected stable version tests for both CLI names.")
    return result, digest


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--archive", type=pathlib.Path, required=True)
    parser.add_argument("--formula", type=pathlib.Path, required=True)
    parser.add_argument("--body-file", type=pathlib.Path, required=True)
    args = parser.parse_args()
    formula, digest = prepare(args.formula.read_text(), args.version, args.commit, args.archive)
    args.formula.write_text(formula)
    args.body_file.write_text(
        f"Update MacBay to {args.version} from immutable source commit `{args.commit}`.\n\n"
        f"- SHA-256: `{digest}`\n"
        "- Build and install the `mb` CLI and its `macbay` alias.\n"
        "- Both formula version checks match the release.\n"
        "- Validation: formula audit, source installation, and formula test.\n")
    print("Prepared formula for MacBay " + args.version + " · SHA-256 " + digest)


if __name__ == "__main__":
    main()
