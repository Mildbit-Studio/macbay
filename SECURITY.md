# Security Policy

MacBay moves and deletes files, so problems that put user data at risk are treated as seriously as conventional vulnerabilities.

## Supported Versions

Fixes are released for the latest stable version only. Check yours with `mb --version` and update with `brew upgrade macbay` before reporting.

## Reporting a Vulnerability

Do not open a public issue. Use [private vulnerability reporting](https://github.com/Mildbit-Studio/macbay/security/advisories/new) instead. Only the maintainers can see the report.

Include:

- The MacBay version, macOS version, and how you installed MacBay
- What an attacker or an unexpected file layout can cause
- Steps to reproduce, using test files rather than real data
- Relevant output, with user names, volume names, and private paths removed

MacBay is maintained by a small team, so response times vary. Please allow time for a fix before publishing details.

## What to Report Privately

- Deleting or overwriting files outside the selected item or MacBay's managed folders
- Following a symbolic link, manifest, or journal on an external drive to an unintended location
- Running unintended commands through file names, paths, or drive contents
- Bypassing signature checks, compatibility blocks, or confirmation prompts
- Problems in the release, signing, or Homebrew update workflow

Use a regular [bug report](https://github.com/Mildbit-Studio/macbay/issues/new/choose) for other problems, such as crashes, incorrect sizes, or an operation that stops safely with an error.

## If You Lost Data

Stop using the affected drive and do not run `mb doctor --fix`, `mb repair`, or `mb teardown`. Copies may remain under `<Volume>/MacBay`, or next to the original path as hidden `.<name>.macbay-*` items. Plain `mb doctor` is read-only and safe to run.
