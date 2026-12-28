<!-- Use a Conventional Commits title, such as: fix(cli): handle a disconnected drive -->

## What and why

<!-- What was wrong or missing, and how does this change it? Link related issues. -->

## Data safety

<!-- Which files can this move, change, or delete? What happens if it is interrupted? Write "None" if it does not touch user files. -->

## Validation

- [ ] `bash scripts/test-safe.sh`
- [ ] `python3 -m unittest discover -s Tests/PackagingTests -v`
- [ ] `swift build -c release`
- [ ] Tests use temporary files, not real apps, caches, or drives

<!-- List anything you could not verify, such as behavior on a physical external drive. -->
