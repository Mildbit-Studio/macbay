# Preparing the 1.10.0 desktop release

MacBay 1.10.0 makes the English native macOS app the primary interface. It adds
confirmed application moves/restores and selected cache removal, first-run drive
and access checks, completion notifications, Finder/copy-path actions, and a
manual stable MacBay update check. Update Center and Recovery Center share the
existing engine with the CLI and TUI.

Track the release in [the v1.10.0 milestone](https://github.com/Mildbit-Studio/macbay/milestone/3)
and [desktop release issue #20](https://github.com/Mildbit-Studio/macbay/issues/20).
The milestone includes Update Center #6, Recovery Center #7, and Homebrew
release automation #10. See [GUI behavior and limits](gui-poc.md).

## Local verification without distribution credentials

```sh
bash scripts/test-safe.sh
python3 -m unittest discover -s Tests/PackagingTests -v
swift build -c release
bash scripts/build-app.sh --dmg
open .build/gui/MacBay.app
```

The safe test runner excludes legacy CLI fixtures requiring physical external
storage. Automated tests use temporary fixtures and never move real applications
or delete user caches.

The packaging script produces:

- `.build/gui/MacBay.app`
- `.build/gui/MacBay-1.10.0-arm64-local.dmg`
- `.build/gui/MacBay-1.10.0-arm64-local.dmg.sha256`
- `MacBay-PoC.dmg`, a compatibility symlink to the current local image

Local artifacts are ad-hoc signed for development. They are not notarized public
downloads. `--debug` selects a debug build. `--distribution` requires a Release
build, a Developer ID Application identity, and notarization credentials; missing
settings stop the script before building.

`Sources/MacBayKit/MacBayVersion.swift` is the single source for the application,
CLI, and TUI version. Packaging stamps that value into `Info.plist` and verifies
the GUI executable agrees. `MACBAY_BUILD_NUMBER` sets `CFBundleVersion`; local
builds default to `1`, and Actions uses its run number.

## Configure signing and notarization

No distribution credentials are included in the repository. First prepare a
**Developer ID Application** certificate and its private key through the Apple
Developer account. An Apple Development certificate is insufficient. Export the
identity as a password-protected `.p12`, and prepare a team App Store Connect API
key accepted by Apple's notary service.

Add the following repository Actions secrets in GitHub Settings → Secrets and
variables → Actions. Encode the `.p12` and `.p8` as Base64 locally; store only the
encoded contents in their corresponding secrets. Do not commit keys, exports,
passwords, or provisioning credentials.

| Secret | Value |
| --- | --- |
| `MACBAY_CERTIFICATE_P12_BASE64` | Base64 contents of the Developer ID Application identity export, including its private key |
| `MACBAY_CERTIFICATE_PASSWORD` | Nonempty password used to export that `.p12` |
| `MACBAY_SIGNING_IDENTITY` | Developer ID Application identity name or certificate fingerprint |
| `MACBAY_NOTARY_KEY_P8_BASE64` | Base64 contents of the notary API private key |
| `MACBAY_NOTARY_KEY_ID` | API key ID |
| `MACBAY_NOTARY_ISSUER` | Team API issuer ID |
| `MACBAY_TAP_TOKEN` | Token limited to `thingk0/homebrew-tap`, with contents and pull-request write access, for the Homebrew job |

The release job requires the six Apple settings. The tap token is used only by
the later Homebrew job; a missing token fails that job without undoing an already
published release.

The workflow imports the certificate into a temporary keychain with access
limited to signing tools. Key files are created with owner-only permissions and
removed in an always-run cleanup step. The tap token is not exposed to Homebrew
audit, formula builds, or tests.

For a local distribution build with an identity already in Keychain, use an
existing notarytool credential profile:

```sh
export MACBAY_SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)'
export MACBAY_NOTARY_PROFILE='your-existing-profile'
bash scripts/build-app.sh --distribution
```

Alternatively, set `MACBAY_NOTARY_KEY_FILE` to a local `.p8` path,
`MACBAY_NOTARY_KEY_ID`, and `MACBAY_NOTARY_ISSUER` instead of the profile.
The script enables hardened runtime and secure timestamps, checks for a
Developer ID Application signature, notarizes and staples the app, then signs,
notarizes, staples, and verifies the DMG. It also assesses the app with Gatekeeper.
Successful output is `MacBay-1.10.0-arm64.dmg` and its SHA-256 file.

Apple's references:
[packaging for distribution](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution),
[notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution),
and [notarization troubleshooting](https://developer.apple.com/documentation/security/resolving-common-notarization-issues).

## Release workflow

After review, validation, and credential setup, put a stable `v1.10.0` tag on the
reviewed commit included in `main`. The Release workflow runs on stable version
tags or through workflow dispatch with an existing stable tag. It refuses a
tag/source/runtime version mismatch or a commit outside `main` history.

The job tests all products before importing credentials. It builds the signed
DMG and stages assets in a draft GitHub release: the DMG, its checksum, and build
metadata containing the source version and commit. A retry verifies the existing
metadata, retains existing assets, validates the remote DMG signature and
stapled ticket, and derives the checksum from that retained artifact. Conflicting
metadata or checksums stop publication. No existing public assets are overwritten.
The draft becomes public only after the asset checks pass.

The Homebrew job then downloads the immutable source commit archive, verifies
its embedded MacBay version, computes its checksum, and updates
`thingk0/homebrew-tap/Formula/macbay.rb`. It builds the `mb` product, preserves the
`macbay` alias, and verifies both runtime versions. Only after strict audit,
source installation, and formula tests does it push the version branch and open
or reuse a pull request. It never pushes directly to the tap's main branch.

## Validation before public distribution

CI compiles the native Liquid Glass branch with Xcode 26.6 on macOS 26 and the
compatible UI with Xcode 16.4 on macOS 15. It also explicitly compiles
`MACBAY_LEGACY_APPEARANCE`, runs hardware-free tests, and uploads a local DMG
for review. Runner toolchains are listed in the
[official macOS 26 image](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md)
and [macOS 15 image](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-arm64-Readme.md).

Before publishing, check the actual signed DMG on a separate Mac/user account:
mount it, copy the app to Applications, launch it with normal Gatekeeper checks,
and verify first-run setup, cancellation, appearance, keyboard access, and
Reduce Transparency/Reduce Motion. Test interrupted operations only with
disposable fixtures. Automated build/test success does not replace visual
review or a clean installation check.
