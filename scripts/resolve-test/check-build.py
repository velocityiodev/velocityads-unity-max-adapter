#!/usr/bin/env python3
"""Checks the output of a resolve-test build against the package's dependencies file.

    check-build.py android <package-dir> <unity-project-dir> <apk> <adapter-class> [<older-package-dir>]
    check-build.py ios <package-dir> <xcode-project-dir>
    check-build.py ios-app <app-bundle>

android:  mainTemplate.gradle declares the adapter once, at the pinned version; the APK contains the
          adapter class at that version and the Velocity Ads SDK. With <older-package-dir> (after an
          update), the APK no longer contains the adapter version that the older package pins, unless
          both packages pin the same one.
ios:      the Xcode project references the adapter's Swift package at the pinned version, links
          with -ObjC, and Info.plist lists every Velocity ad network ID exactly once.
ios-app:  the built app embeds the Velocity Ads SDK framework and its player.
"""
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
import zipfile
from collections import Counter
from pathlib import Path

SDK_CLASS = "io.velocityads.sdk.VelocityAds"
SDK_FRAMEWORK = "VelocityAdsSDK.framework"
PLAYER_FILE = "velocity_player.html"

errors = []


def check(condition, message):
    print(f"{'✅' if condition else '❌'} {message}")
    if not condition:
        errors.append(message)


def dependencies_root(package_dir):
    files = list(Path(package_dir, "Editor").glob("*Dependencies.xml"))
    if len(files) != 1:
        sys.exit(f"❌ expected one *Dependencies.xml in {package_dir}/Editor, found {len(files)}")
    return ET.parse(files[0]).getroot()


def dependencies(package_dir):
    swift = dependencies_root(package_dir).find("./remoteSwiftPackages/remoteSwiftPackage")
    product = swift.find("swiftPackage")
    return swift.get("url"), swift.get("version"), product.get("name")


def android_spec(package_dir):
    """io.velocity:max-mediation:[0.14.0.0] -> ("io.velocity:max-mediation", "0.14.0.0")"""
    spec = dependencies_root(package_dir).find("./androidPackages/androidPackage").get("spec")
    artifact, version = spec.rsplit(":", 1)
    return artifact, version.strip("[]")


def ad_network_ids(package_dir):
    """The two ID lists as the package writes them: (SKAdNetworkItems, AdNetworkIdentifiers)."""
    text = Path(package_dir, "Editor", "VelocityAdsAdNetworkIds.cs").read_text()

    def array(name):
        block = re.search(rf"\b{name}\s*=\s*\{{(.*?)\}};", text, re.S)
        if not block:
            sys.exit(f"❌ {name} not found in VelocityAdsAdNetworkIds.cs")
        return {i.lower() for i in re.findall(r'"([^"]+)"', block.group(1))}

    return array("SkAdNetworkIds"), array("AdAttributionKitIds")


def descriptor(class_name):
    return ("L" + class_name.replace(".", "/") + ";").encode()


def check_android(package_dir, project_dir, apk, adapter_class, older_package_dir=None):
    artifact, version = android_spec(package_dir)
    template = Path(project_dir, "Assets", "Plugins", "Android", "mainTemplate.gradle")
    lines = [l.strip() for l in template.read_text().splitlines() if artifact + ":" in l] if template.exists() else []
    check(len(lines) == 1 and f"{artifact}:[{version}]" in lines[0],
          f"mainTemplate.gradle declares {artifact}:[{version}] once (found {lines})")

    with zipfile.ZipFile(apk) as z:
        dex = b"".join(z.read(n) for n in z.namelist() if re.fullmatch(r"classes\d*\.dex", n))
    check(dex, f"{apk} contains dex files")
    check(descriptor(adapter_class) in dex, f"the APK contains the adapter class {adapter_class}")
    # The native adapter reports its version as a string constant.
    check(version.encode() in dex, f"the APK contains adapter version {version}")
    older_version = android_spec(older_package_dir)[1] if older_package_dir else version
    if older_version != version:
        check(older_version.encode() not in dex, f"the APK no longer contains adapter version {older_version}")
    check(descriptor(SDK_CLASS) in dex, f"the APK contains the Velocity Ads SDK ({SDK_CLASS})")


def check_ios(package_dir, project_dir):
    url, version, product = dependencies(package_dir)
    project = Path(project_dir, "Unity-iPhone.xcodeproj", "project.pbxproj").read_text()

    refs = re.findall(r"isa = XCRemoteSwiftPackageReference;\s*repositoryURL = \"?([^\";]+)\"?;\s*"
                      r"requirement = \{\s*kind = (\w+);\s*version = \"?([^\";]+)\"?;", project)
    ours = [(kind, v) for u, kind, v in refs if u.rstrip("/").lower() == url.lower()]
    check(len(ours) >= 1, f"the Xcode project references {url}")
    # After an Append export, Google's EDM4U lists every Swift package twice (the host SDK's too).
    # Xcode builds that project; what matters is that every reference pins the same exact version.
    if len(ours) > 1:
        print(f"ℹ️  {len(ours)} references to {url} (the dependency manager adds one per export)")
    check(ours and set(ours) == {("exactVersion", version)},
          f"every reference pins exactly {version} (found {sorted(set(ours))})")
    check(re.search(rf"productName = \"?{re.escape(product)}\"?;", project) is not None,
          f"a target links the {product} product")
    check('"-ObjC"' in project, "the Xcode project links with -ObjC")

    with open(Path(project_dir, "Info.plist"), "rb") as f:
        plist = plistlib.load(f)
    skan, aak = ad_network_ids(package_dir)
    listed = Counter(item.get("SKAdNetworkIdentifier", "").lower() for item in plist.get("SKAdNetworkItems", []))
    check(skan <= set(listed), f"Info.plist lists all {len(skan)} Velocity SKAdNetworkItems entries "
                               f"(missing {sorted(skan - set(listed))[:5]})")
    dupes = sorted(i for i, n in listed.items() if n > 1)
    check(not dupes, f"no SKAdNetwork ID is listed twice (duplicates: {dupes[:5]})")
    listed_aak = Counter(i.lower() for i in plist.get("AdNetworkIdentifiers", []))
    check(aak <= set(listed_aak), f"Info.plist lists all {len(aak)} Velocity AdNetworkIdentifiers entries "
                                f"(missing {sorted(aak - set(listed_aak))[:5]})")
    dupes = sorted(i for i, n in listed_aak.items() if n > 1)
    check(not dupes, f"no AdAttributionKit ID is listed twice (duplicates: {dupes[:5]})")


def check_ios_app(app):
    framework = Path(app, "Frameworks", SDK_FRAMEWORK)
    check(framework.is_dir(), f"the app embeds {SDK_FRAMEWORK}")
    check(Path(framework, PLAYER_FILE).is_file(), f"the embedded framework carries {PLAYER_FILE}")


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    command, args = sys.argv[1], sys.argv[2:]
    if command == "android" and len(args) in (4, 5):
        check_android(*args)
    elif command == "ios" and len(args) == 2:
        check_ios(*args)
    elif command == "ios-app" and len(args) == 1:
        check_ios_app(*args)
    else:
        sys.exit(__doc__)
    if errors:
        sys.exit(f"\n{len(errors)} check(s) failed")


if __name__ == "__main__":
    main()
