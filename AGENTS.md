# AGENTS.md — velocityads-unity-max-adapter

Engineering guide for contributors and coding agents working on the Velocity Ads AppLovin MAX adapter package for Unity.

---

## ⚠️ This is a public repository

This repository is publicly visible. Every file in it — `README.md`, `CHANGELOG.md`, source code comments, commit messages, and any other documentation — can be read by anyone, including publishers, competitors, and the general public.

### What must never appear in this repo

- Internal repository names (e.g. SDK internal repos, internal tooling repos).
- Internal field names, API paths, server endpoints, or request/response structures that are not part of the public SDK surface.
- Roadmap information: future mediation platforms, future adapter plans, or any unreleased product direction.
- Naming convention strategy documents or internal architecture decisions.
- CI secrets, credentials, or values — and any prose about them (formats, provenance, where a key is reused). The workflow YAML already validates and names the secrets it needs; do not duplicate that in documentation.
- References to internal tools, dashboards, or services not accessible to publishers.
- Internal SDK bridge APIs and how telemetry or analytics are attributed.
- Maintainer release runbooks. The step-by-step release procedure lives in the team's internal documentation, not in this repo. The workflow's dispatch inputs are self-describing for anyone with permission to run it.

### What belongs here

- `README.md` — **publisher-facing only**: install, MAX dashboard setup, requirements, compatibility, troubleshooting.
- Public-facing `CHANGELOG.md` entries describing user-visible changes.

### Rule for coding agents

Before writing or editing any file that will be committed to this repo, ask: *could a publisher or external developer read this and learn something we did not intend to disclose?* If yes, rewrite or omit it.

---

## Project overview

The package contains no runtime code. Publishers keep using the AppLovin MAX Unity API. The package declares the native adapters as dependencies and adds an iOS post-build step.

- **Native adapters it pulls in:** `io.velocity:max-mediation` (Maven Central) and the `velocityads-ios-max-adapter` Swift package.
- **Dependency resolution:** the External Dependency Manager that the MAX Unity plugin brings reads `Editor/VelocityAdsMaxDependencies.xml`. Android needs Gradle template mode; iOS needs Swift Package Manager.
- **Minimum Unity:** 6000.3.
- **Distribution:** a `.unitypackage` attached to each GitHub Release, and Package Manager install by git URL (`?path=Assets/VelocityAdsMaxAdapter#<version>`).

---

## Layout

```
Assets/VelocityAdsMaxAdapter/                 # the package; same tree for both install channels
├── package.json                              # Package Manager manifest (encoded version, see Versioning)
├── LICENSE.md                                # copy of the root LICENSE; CI checks they match
└── Editor/
    ├── VelocityAdsMaxDependencies.xml        # native dependencies, pinned to exact versions
    ├── VelocityAdsMaxIosPostProcessor.cs     # iOS: setup checks, ad network IDs in Info.plist
    ├── VelocityAdsMaxAndroidPreProcessor.cs  # Android: checks the main Gradle template
    ├── VelocityAdsAdNetworkIds.cs            # SKAdNetwork and AdAttributionKit IDs
    └── VelocityAds.MaxAdapter.Editor.asmdef  # Editor-only assembly
scripts/pack-unitypackage.sh                  # builds the .unitypackage; --check validates .meta files
scripts/check-versions.py                     # checks that every version in the repo agrees
scripts/check-release-*.sh                    # release.yml: is the PR approved, can the account publish
scripts/check-release.test.sh                 # tests for the two scripts above; tests.yml runs it
scripts/resolve-test/                         # builds clean Unity projects with the package and checks them
.github/workflows/tests.yml                   # static checks on PRs
.github/workflows/resolve-matrix.yml          # runs scripts/resolve-test on PRs, weekly and before a release
.github/workflows/release.yml                 # validate → pack + resolve matrix → tag + GitHub Release → merge the release PR
```

---

## Rules

- **Commit every `.meta` file and never regenerate a GUID.** Publishers upgrade by importing over the previous version; a changed GUID breaks references and leaves duplicates. `scripts/pack-unitypackage.sh --check` fails on a missing, orphaned or duplicate `.meta`.
- **iOS Swift package target stays `Main`.** `All` also links the static adapter into `UnityFramework`, which duplicates its Objective-C classes.
- **Post-build steps are idempotent.** Unity's "Append" build runs them again on the same Xcode project.
- **The ad network IDs match** https://docs.velocity.io/ios/skadnetwork. Update `VelocityAdsAdNetworkIds.cs` whenever that page changes.
- **No runtime code.** Everything lives in the Editor-only assembly.
- **Adapter class names** (set in publishers' MAX dashboards) do not change: `com.applovin.mediation.adapters.VelocityAdsMediationAdapter` (Android) and `VelocityAdsMaxAdapter` (iOS).

---

## Versioning

The release version has 4 segments: `<sdkMajor>.<sdkMinor>.<sdkPatch>.<unityBuild>`.

- The first three segments equal the Velocity Ads SDK version that the package pins.
- The fourth segment counts Unity package releases for that SDK version, starting at 0. It is not the native adapters' fourth segment, so the README compatibility table is the only place that says which native versions a package version contains.
- `package.json` uses the encoded form, because Package Manager accepts 3 segments only: each segment is zero-padded to 2 digits and concatenated (`0.14.0.0` → `140000.0.0`).
- The git tag, GitHub Release and `.unitypackage` name use the 4-segment form.

A version bump touches `package.json` (version), `VelocityAdsMaxDependencies.xml`, the top `CHANGELOG.md` entry, and the README compatibility table and git URLs. `tests.yml` checks that they agree.

---

## Verification

```bash
scripts/pack-unitypackage.sh --check                  # .meta files
scripts/pack-unitypackage.sh build/test.unitypackage  # pack
scripts/check-release.test.sh                         # release script tests
```

CI builds clean Unity projects with this package (`.github/workflows/resolve-matrix.yml`): it resolves the native dependencies on Android and iOS, builds, and on iOS launches the app in the Simulator. To run one job locally:

```bash
scripts/resolve-test/resolve-test.sh --hosts max --channel unitypackage --platform android
```

CI does not show ads. Before a release, build a project that has the MAX plugin and this package installed, for Android and iOS on the minimum and the newest supported Unity LTS, and show an interstitial, a rewarded and a banner ad on a real device for each platform.

---

## Changelog convention

Follow [Keep a Changelog](https://keepachangelog.com). Use `### Added`, `### Changed`, `### Fixed`, `### Breaking Changes`. Write for publishers. While a version is in progress its heading is `## [<version>] - Unreleased`; the release workflow runs `scripts/check-versions.py --release`, which requires `## [<version>] - YYYY-MM-DD` and entry text, so date the heading in the last commit before releasing.
