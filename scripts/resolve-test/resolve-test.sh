#!/usr/bin/env bash
# Builds a clean Unity project with the host ad plugins and this package, then checks that the
# native dependencies resolved. This is what a publisher does on first install.
#
#   scripts/resolve-test/resolve-test.sh --hosts <max|gma|max+gma> --channel <unitypackage|git>
#                                        --platform <android|ios> [--spm-off] [--work <dir>]
#
#   --hosts      host plugins to install: AppLovin MAX (brings Google's EDM4U), Google Mobile Ads
#                (brings Unity's External Dependency Manager), or both
#   --channel    install this package from a .unitypackage built from the checkout, or by git URL
#                (a file:// URL to the checkout's HEAD commit, so commit your changes first)
#   --platform   android: resolve, build an APK, check the adapter and the SDK are in it.
#                ios: export the Xcode project and check it; export again with Append and check
#                again. On macOS, also build for the iOS Simulator, check the SDK
#                framework is embedded, and launch the app.
#   --spm-off    iOS only: turn off Swift Package Manager Integration and expect the build to stop
#                with the package's message
#
# Environment:
#   UNITY               Unity editor binary (default: the Unity Hub install of UNITY_VERSION)
#   UNITY_VERSION       default 6000.3.30f1
#   MAX_PLUGIN_VERSION  AppLovin MAX Unity plugin, a version such as 9.7.1, or "latest" (default 9.7.1)
#   GMA_PLUGIN_VERSION  Google Mobile Ads Unity plugin, a version such as 11.7.0, or "latest" (default 11.7.0)
#   UNITY_EDM_VERSION   pin Unity's External Dependency Manager, or "latest"; by default the version the
#                       Google Mobile Ads plugin asks for
#   IOS_SIMULATOR       simulator device type for the launch check (default: the first available iPhone)
#   GITHUB_TOKEN        optional, raises the GitHub API rate limit for the MAX plugin download
set -euo pipefail

# ── Mediation-specific values: the only lines that differ between the adapter repos ──
PACKAGE_NAME="${PACKAGE_NAME:-VelocityAdsMaxAdapter}"
ANDROID_ADAPTER_CLASS="com.applovin.mediation.adapters.VelocityAdsMediationAdapter"

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PACKAGE_DIR="$ROOT/Assets/$PACKAGE_NAME"
UNITY_VERSION="${UNITY_VERSION:-6000.3.30f1}"
UNITY="${UNITY:-/Applications/Unity/Hub/Editor/$UNITY_VERSION/Unity.app/Contents/MacOS/Unity}"
MAX_PLUGIN_VERSION="${MAX_PLUGIN_VERSION:-9.7.1}"
GMA_PLUGIN_VERSION="${GMA_PLUGIN_VERSION:-11.7.0}"
UNITY_EDM_VERSION="${UNITY_EDM_VERSION:-}"
SPM_OFF_MESSAGE="does not reference the Velocity Ads"

HOSTS="" CHANNEL="" PLATFORM="" SPM_OFF=0 WORK=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --hosts) HOSTS="$2"; shift 2 ;;
    --channel) CHANNEL="$2"; shift 2 ;;
    --platform) PLATFORM="$2"; shift 2 ;;
    --spm-off) SPM_OFF=1; shift ;;
    --work) WORK="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
case "$HOSTS" in max|gma|max+gma) ;; *) echo "--hosts must be max, gma or max+gma" >&2; exit 2 ;; esac
case "$CHANNEL" in unitypackage|git) ;; *) echo "--channel must be unitypackage or git" >&2; exit 2 ;; esac
case "$PLATFORM" in android|ios) ;; *) echo "--platform must be android or ios" >&2; exit 2 ;; esac
if [ "$SPM_OFF" = 1 ] && [ "$PLATFORM" != ios ]; then echo "--spm-off needs --platform ios" >&2; exit 2; fi
[ -x "$UNITY" ] || { echo "Unity editor not found at $UNITY (set UNITY or UNITY_VERSION)" >&2; exit 2; }
has_host() { [[ "+$HOSTS+" == *"+$1+"* ]]; }

WORK="${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/resolve-test.XXXXXX")}"
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
PROJECT="$WORK/project"
LOGS="$WORK/logs"
rm -rf "$PROJECT"
mkdir -p "$LOGS" "$WORK/downloads"
echo "▶ $HOSTS / $CHANNEL / $PLATFORM$([ "$SPM_OFF" = 1 ] && echo ' / SPM off'), Unity $("$UNITY" -version 2>/dev/null || echo "$UNITY_VERSION"), work dir $WORK"

# Runs Unity in batch mode on the project. On failure, prints the end of the log.
# The project opens on the target platform: switching platform inside -executeMethod does not
# recompile scripts before the build, so code under #if UNITY_IOS or UNITY_ANDROID (the
# dependency managers' and this package's) would not run.
case "$PLATFORM" in android) BUILD_TARGET=Android ;; ios) BUILD_TARGET=iOS ;; esac
unity() {
  local name="$1"; shift
  local log="$LOGS/$name.log"
  echo "  unity: $name"
  if ! "$UNITY" -batchmode -nographics -quit -logFile "$log" "$@"; then
    echo "::group::end of $log"; tail -n 80 "$log"; echo "::endgroup::"
    return 1
  fi
}

json_get() { python3 -I -c 'import json,sys; d=json.load(sys.stdin)
for k in sys.argv[1:]: d=d[k]
print(d)' "$@"; }

github_api() {
  local auth=()
  [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  curl -fsSL ${auth[@]+"${auth[@]}"} -H "Accept: application/vnd.github+json" "https://api.github.com/$1"
}

# ── 1. Clean project ──
unity create -createProject "$PROJECT"  # no -buildTarget: the project does not exist yet

# The MAX plugin needs uGUI, which a batch-mode project does not have. The Google Mobile Ads plugin
# and Unity's External Dependency Manager come from OpenUPM and the Unity registry.
GMA_RESOLVED="" EDM_RESOLVED=""
if has_host gma; then
  GMA_RESOLVED="$GMA_PLUGIN_VERSION"
  if [ "$GMA_RESOLVED" = latest ]; then
    GMA_RESOLVED=$(curl -fsSL https://package.openupm.com/com.google.ads.mobile | json_get dist-tags latest)
  fi
fi
if [ -n "$UNITY_EDM_VERSION" ]; then
  EDM_RESOLVED="$UNITY_EDM_VERSION"
  if [ "$EDM_RESOLVED" = latest ]; then
    EDM_RESOLVED=$(curl -fsSL https://packages.unity.com/com.unity.external-dependency-manager | json_get dist-tags latest)
  fi
fi
GIT_URL=""
if [ "$CHANNEL" = git ]; then
  if [ -n "$(git -C "$ROOT" status --porcelain -- "Assets/$PACKAGE_NAME")" ]; then
    echo "⚠️  Assets/$PACKAGE_NAME has uncommitted changes; the git channel tests HEAD, without them"
  fi
  GIT_URL="git+file://$ROOT?path=Assets/$PACKAGE_NAME#$(git -C "$ROOT" rev-parse HEAD)"
fi
python3 -I - "$PROJECT/Packages/manifest.json" "$PACKAGE_DIR/package.json" "$GMA_RESOLVED" "$EDM_RESOLVED" "$GIT_URL" <<'PY'
import json, sys
manifest_path, package_json, gma, edm, git_url = sys.argv[1:]
m = json.load(open(manifest_path))
deps = m["dependencies"]
deps["com.unity.ugui"] = "2.0.0"
if gma:
    m.setdefault("scopedRegistries", []).append(
        {"name": "OpenUPM", "url": "https://package.openupm.com", "scopes": ["com.google"]})
    deps["com.google.ads.mobile"] = gma
if edm:
    deps["com.unity.external-dependency-manager"] = edm
if git_url:
    deps[json.load(open(package_json))["name"]] = git_url
json.dump(m, open(manifest_path, "w"), indent=2)
PY

# ── 2. Host plugins and this package ──
MAX_RESOLVED=""
if has_host max; then
  if [ "$MAX_PLUGIN_VERSION" = latest ]; then
    release=$(github_api repos/AppLovin/AppLovin-MAX-Unity-Plugin/releases/latest)
  else
    release=$(github_api "repos/AppLovin/AppLovin-MAX-Unity-Plugin/releases/tags/release_${MAX_PLUGIN_VERSION//./_}")
  fi
  asset_url=$(printf '%s' "$release" | python3 -I -c 'import json,sys
assets=[a for a in json.load(sys.stdin)["assets"] if a["name"].endswith(".unitypackage")]
if len(assets)!=1: sys.exit("expected one .unitypackage asset, found %d" % len(assets))
print(assets[0]["browser_download_url"])')
  MAX_RESOLVED=$(basename "$asset_url")
  curl -fsSL -o "$WORK/downloads/$MAX_RESOLVED" "$asset_url"
  # Opening the project also installs the UPM packages from the manifest.
  unity import-max -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -importPackage "$WORK/downloads/$MAX_RESOLVED"
else
  unity open -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET"
fi
if [ "$CHANNEL" = unitypackage ]; then
  PACKAGE_NAME="$PACKAGE_NAME" "$ROOT/scripts/pack-unitypackage.sh" "$WORK/downloads/$PACKAGE_NAME.unitypackage" >/dev/null
  unity import-package -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -importPackage "$WORK/downloads/$PACKAGE_NAME.unitypackage"
fi

# ── 3. Settings from the package README ──
# MAX only: Google's EDM4U resolves into the custom main Gradle template and enables Jetifier in the
# custom Gradle properties template, so the publisher turns both on. Unity's External Dependency
# Manager creates the templates itself.
if [ "$HOSTS" = max ] && [ "$PLATFORM" = android ]; then
  # Same as turning on Custom Main Gradle Template and Custom Gradle Properties Template in Player
  # Settings: copy the editor's templates.
  # macOS: <version>/Unity.app/Contents/MacOS/Unity, templates in <version>/PlaybackEngines.
  # Linux: <editor>/Unity, templates in <editor>/Data/PlaybackEngines.
  template=""
  for engines in "$(dirname "$UNITY")/../../../PlaybackEngines" "$(dirname "$UNITY")/Data/PlaybackEngines"; do
    candidate="$engines/AndroidPlayer/Tools/GradleTemplates"
    if [ -f "$candidate/mainTemplate.gradle" ]; then template="$candidate"; break; fi
  done
  [ -n "$template" ] || { echo "❌ Gradle templates not found next to $UNITY (is Android Build Support installed?)"; exit 1; }
  mkdir -p "$PROJECT/Assets/Plugins/Android"
  cp "$template/mainTemplate.gradle" "$template/gradleTemplate.properties" "$PROJECT/Assets/Plugins/Android/"
fi
# iOS resolver: Swift packages, no CocoaPods. EDM4U reads Swift packages only with Podfile Generation
# on (MAX README); Unity's manager does not need it (Google Mobile Ads README).
if [ "$HOSTS" = max ]; then PODFILE=True; else PODFILE=False; fi
if [ "$SPM_OFF" = 1 ]; then SPM=False; else SPM=True; fi
python3 -I - "$PROJECT/ProjectSettings/GvhProjectSettings.xml" "$PODFILE" "$SPM" <<'PY'
import os, sys
import xml.etree.ElementTree as ET
path, podfile, spm = sys.argv[1:]
root = ET.parse(path).getroot() if os.path.exists(path) else ET.Element("projectSettings")
wanted = {
    "Google.IOSResolver.SwiftPackageManagerEnabled": spm,
    "Google.IOSResolver.PodfileEnabled": podfile,
    "Google.IOSResolver.CocoapodsIntegrationMethod": "0",  # None
    "Google.IOSResolver.AutoPodToolInstallInEditor": "False",
}
for name, value in wanted.items():
    node = root.find(f"projectSetting[@name='{name}']")
    if node is None:
        node = ET.SubElement(root, "projectSetting", name=name)
    node.set("value", value)
ET.ElementTree(root).write(path, encoding="utf-8", xml_declaration=True)
PY
mkdir -p "$PROJECT/Assets/Editor"
cp "$HERE/ResolveTest.cs" "$PROJECT/Assets/Editor/"

# Which dependency manager and versions ended up in the project, for the job summary.
EDM_IN_PROJECT=$(python3 -I - "$PROJECT" <<'PY'
import json, re, sys
from pathlib import Path
p = Path(sys.argv[1])
lock = p / "Packages" / "packages-lock.json"
deps = json.load(open(lock))["dependencies"] if lock.exists() else {}
if "com.unity.external-dependency-manager" in deps:
    print("Unity EDM " + deps["com.unity.external-dependency-manager"]["version"])
else:
    # EDM4U keeps its DLLs in Assets/ExternalDependencyManager/Editor/<version>/.
    editor = p / "Assets" / "ExternalDependencyManager" / "Editor"
    versions = [d.name for d in editor.glob("*") if d.is_dir() and re.fullmatch(r"[\d.]+", d.name)]
    print("EDM4U " + max(versions, key=lambda v: [int(x) for x in v.split(".")]) if versions else "no dependency manager found")
PY
)
echo "  hosts: ${MAX_RESOLVED:+MAX $MAX_RESOLVED }${GMA_RESOLVED:+GMA $GMA_RESOLVED }· $EDM_IN_PROJECT"

# ── 4. Build and check ──
CHECK="python3 -I $HERE/check-build.py"
if [ "$PLATFORM" = android ]; then
  APK="$WORK/build/resolve-test.apk"
  RESOLVE_OUT="$APK" unity build-android -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.Android
  $CHECK android "$PACKAGE_DIR" "$APK" "$ANDROID_ADAPTER_CLASS"
  echo "✅ $HOSTS / $CHANNEL / android passed"
  exit 0
fi

XCODE="$WORK/build/ios"
if [ "$SPM_OFF" = 1 ]; then
  if RESOLVE_OUT="$XCODE" unity build-ios -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.IOS; then
    echo "❌ the iOS build succeeded with Swift Package Manager Integration off; it should have stopped"
    exit 1
  fi
  if ! grep -q "$SPM_OFF_MESSAGE" "$LOGS/build-ios.log"; then
    echo "❌ the iOS build failed, but not with the package's message (\"$SPM_OFF_MESSAGE\")"
    exit 1
  fi
  echo "✅ the iOS build stopped with the package's message"
  echo "✅ $HOSTS / $CHANNEL / ios / SPM off passed"
  exit 0
fi

SIM=0
[ "$(uname)" = Darwin ] && command -v xcodebuild >/dev/null && SIM=1
IOS_SDK=$([ "$SIM" = 1 ] && echo simulator || echo device)
RESOLVE_OUT="$XCODE" RESOLVE_IOS_SDK="$IOS_SDK" unity build-ios -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.IOS
$CHECK ios "$PACKAGE_DIR" "$XCODE"

# A second export with Append runs every build step again on the same project. Info.plist must not
# change, and the project checks must still pass: one reference to the adapter, no ID twice. (The
# dependency manager re-adds Swift packages with new object IDs on every export, so the project
# file itself changes.)
before=$(shasum < "$XCODE/Info.plist")
RESOLVE_OUT="$XCODE" RESOLVE_IOS_SDK="$IOS_SDK" RESOLVE_IOS_APPEND=1 unity build-ios-append -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.IOS
if [ "$before" != "$(shasum < "$XCODE/Info.plist")" ]; then
  echo "❌ an Append export changed Info.plist"
  exit 1
fi
echo "✅ an Append export leaves Info.plist unchanged"
$CHECK ios "$PACKAGE_DIR" "$XCODE"

if [ "$SIM" = 0 ]; then
  echo "✅ $HOSTS / $CHANNEL / ios passed (export checks only: the Simulator build needs macOS and Xcode)"
  exit 0
fi

# ── 5. Simulator build and launch ──
DERIVED="$WORK/build/DerivedData"
echo "  xcodebuild: Unity-iPhone for the iOS Simulator"
if ! xcodebuild -project "$XCODE/Unity-iPhone.xcodeproj" -scheme Unity-iPhone -configuration Release \
     -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
     CODE_SIGNING_ALLOWED=NO build > "$LOGS/xcodebuild.log" 2>&1; then
  echo "::group::xcodebuild errors"; grep -E 'error:|BUILD FAILED' "$LOGS/xcodebuild.log" | head -40; echo "::endgroup::"
  echo "❌ xcodebuild failed, see $LOGS/xcodebuild.log"
  exit 1
fi
APP=$(find "$DERIVED/Build/Products/Release-iphonesimulator" -maxdepth 1 -name '*.app' | head -1)
$CHECK ios-app "$APP"

# The newest iOS runtime, and an iPhone it supports (or IOS_SIMULATOR, a device type identifier).
read -r runtime device_type < <(xcrun simctl list runtimes -j | python3 -I -c 'import json,os,sys
import re
rs=[r for r in json.load(sys.stdin)["runtimes"] if r["platform"]=="iOS" and r["isAvailable"]]
# Skip runtimes made for one device model (their identifier ends with the model).
rs=[r for r in rs if re.search(r"iOS-\d+-\d+$", r["identifier"])] or rs
r=rs[-1]
phones=[t["identifier"] for t in r.get("supportedDeviceTypes",[]) if t["name"].startswith("iPhone")]
print(r["identifier"], os.environ.get("IOS_SIMULATOR") or phones[-1])')
UDID=$(xcrun simctl create resolve-test "$device_type" "$runtime")
cleanup_sim() { xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true; xcrun simctl delete "$UDID" >/dev/null 2>&1 || true; }
trap cleanup_sim EXIT
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" >/dev/null
xcrun simctl install "$UDID" "$APP"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")
xcrun simctl launch "$UDID" "$BUNDLE_ID" > "$LOGS/launch.txt"
sleep 15
# A framework that is linked but not embedded crashes the app at launch ("Library not loaded").
if xcrun simctl spawn "$UDID" launchctl list | grep -q "UIKitApplication:$BUNDLE_ID"; then
  echo "✅ the app is still running 15 seconds after launch"
else
  echo "❌ the app is not running 15 seconds after launch"
  find ~/Library/Logs/DiagnosticReports -newer "$LOGS/launch.txt" -name '*.ips' -exec head -c 3000 {} \; 2>/dev/null || true
  exit 1
fi
echo "✅ $HOSTS / $CHANNEL / ios passed"
