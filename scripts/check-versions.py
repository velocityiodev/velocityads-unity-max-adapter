#!/usr/bin/env python3
"""Checks that every place that states the package version agrees.

    scripts/check-versions.py                        uses the top CHANGELOG.md entry as the version
    scripts/check-versions.py 0.14.0.0               also requires that version
    scripts/check-versions.py --release 0.14.0.0     also requires a dated, non-empty CHANGELOG entry

Prints the pinned native versions and coordinates, as read from the dependencies file,
as GitHub Actions outputs when GITHUB_OUTPUT is set.
"""
import json
import os
import re
import sys
import xml.etree.ElementTree as ET
from datetime import date
from pathlib import Path

# ── Mediation-specific values: the only lines that differ between the adapter repos ──
# The workflows set PACKAGE_NAME; the default is for local runs.
PACKAGE_NAME = os.environ.get("PACKAGE_NAME", "VelocityAdsMaxAdapter")
DEPENDENCIES_FILE = "VelocityAdsMaxDependencies.xml"
ANDROID_ARTIFACT = "io.velocity:max-mediation"
IOS_ADAPTER_URL = "https://github.com/velocityiodev/velocityads-ios-max-adapter.git"
UNITY_REPO = "velocityads-unity-max-adapter"
SWIFT_TARGET = "Main"  # MAX links its SDK into the app target

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = ROOT / "Assets" / PACKAGE_NAME
DEPENDENCIES = PACKAGE / "Editor" / DEPENDENCIES_FILE
VERSION_RE = re.compile(r"^\d+\.\d+\.\d+\.\d+$")

errors = []


def fail(message):
    errors.append(message)
    print(f"❌ {message}")


def encode(version):
    """0.14.0.0 -> 140000.0.0: each segment zero-padded to 2 digits, concatenated."""
    a, b, c, d = (int(x) for x in version.split("."))
    for segment in (b, c, d):
        if segment > 99:
            raise ValueError(f"{version}: segments after the first must be below 100")
    return f"{int(f'{a}{b:02d}{c:02d}{d:02d}')}.0.0"


def decode(encoded):
    """140000.0.0 -> 0.14.0.0"""
    n = int(encoded.split(".")[0])
    return f"{n // 1000000}.{n // 10000 % 100}.{n // 100 % 100}.{n % 100}"


def sdk_version(version):
    return ".".join(version.split(".")[:3])


args = sys.argv[1:]
release = "--release" in args
args = [a for a in args if a != "--release"]

if not PACKAGE.is_dir():
    fail(f"Package folder Assets/{PACKAGE_NAME} does not exist (PACKAGE_NAME={PACKAGE_NAME})")
    sys.exit(1)

changelog = (ROOT / "CHANGELOG.md").read_text()
top = re.search(r"^## \[([^\]]+)\](.*)$", changelog, re.MULTILINE)
version = top.group(1) if top else ""
if not VERSION_RE.match(version):
    fail(f"Top CHANGELOG.md entry is not a 4-segment version: '{version}'")
    sys.exit(1)
if args and args[0] != version:
    fail(f"Requested version {args[0]} does not match the top CHANGELOG.md entry {version}")

if release:
    # The tagged CHANGELOG is what publishers read, so a release needs a real date and entry text.
    heading_date = re.fullmatch(r"\s+-\s+(\d{4}-\d{2}-\d{2})\s*", top.group(2))
    try:
        date.fromisoformat(heading_date.group(1) if heading_date else "")
    except ValueError:
        fail(f"CHANGELOG.md heading for {version} needs a release date, like '## [{version}] - YYYY-MM-DD': '{top.group(0)}'")
    next_heading = re.search(r"^## ", changelog[top.end():], re.MULTILINE)
    body = changelog[top.end():top.end() + next_heading.start()] if next_heading else changelog[top.end():]
    if not body.strip():
        fail(f"CHANGELOG.md entry for {version} is empty")

package = json.loads((PACKAGE / "package.json").read_text())
if package.get("version") != encode(version):
    fail(f"package.json version is {package.get('version')}, expected {encode(version)} for {version}")

deps = ET.parse(DEPENDENCIES).getroot()
android_specs = [e.get("spec") for e in deps.iter("androidPackage")]
swift_packages = [e for e in deps.iter("remoteSwiftPackage")]
if len(android_specs) != 1 or len(swift_packages) != 1:
    fail("Expected exactly one androidPackage and one remoteSwiftPackage in the dependencies file")
    sys.exit(1)

android_match = re.fullmatch(re.escape(ANDROID_ARTIFACT) + r":\[(\d+\.\d+\.\d+\.\d+)\]", android_specs[0])
if not android_match:
    fail(f"androidPackage spec must pin an exact version, like {ANDROID_ARTIFACT}:[0.14.0.0]: {android_specs[0]}")
    sys.exit(1)
android_version = android_match.group(1)
android_group, android_artifact = ANDROID_ARTIFACT.split(":")

ios_url = swift_packages[0].get("url", "")
if ios_url != IOS_ADAPTER_URL:
    fail(f"remoteSwiftPackage url must be {IOS_ADAPTER_URL}, found '{ios_url}'")

ios_encoded = swift_packages[0].get("version", "")
if not re.fullmatch(r"\d+\.0\.0", ios_encoded):
    fail(f"remoteSwiftPackage version must be an encoded tag like 140000.0.0: '{ios_encoded}'")
    sys.exit(1)
ios_version = decode(ios_encoded)

for name, native in (("Android adapter", android_version), ("iOS adapter", ios_version)):
    if sdk_version(native) != sdk_version(version):
        fail(f"{name} {native} is for SDK {sdk_version(native)}, but the package is {version}")

for target in (e.get("target") for e in swift_packages[0].iter("swiftPackage")):
    if (target or "UnityFramework") != SWIFT_TARGET:
        fail(f"swiftPackage target must be {SWIFT_TARGET}, found '{target or 'UnityFramework (the default)'}'")

readme = (ROOT / "README.md").read_text()
row = f"| {version} | {android_version} | {ios_version} | {sdk_version(version)} |"
if row not in readme:
    fail(f"README compatibility table has no row: {row}")
for tag in set(re.findall(re.escape(UNITY_REPO) + r"\.git\?path=[^#\s]+#([^\s\"`]+)", readme)):
    if tag != version:
        fail(f"README git URL points at #{tag}, expected #{version}")

if (PACKAGE / "LICENSE.md").read_text() != (ROOT / "LICENSE").read_text():
    fail(f"Assets/{PACKAGE_NAME}/LICENSE.md differs from LICENSE")

if errors:
    sys.exit(1)

print(f"✅ Package {version} ({encode(version)}): Android adapter {android_version}, iOS adapter {ios_version} ({ios_encoded})")
if "GITHUB_OUTPUT" in os.environ:
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        out.write(f"version={version}\nandroid_version={android_version}\n")
        out.write(f"android_group={android_group}\nandroid_artifact={android_artifact}\n")
        out.write(f"ios_version={ios_version}\nios_tag={ios_encoded}\nios_url={ios_url}\n")
