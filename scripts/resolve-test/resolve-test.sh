#!/usr/bin/env bash
# Builds a clean Unity project with the host ad plugins and this package, then checks that the
# native dependencies resolved. This is what a publisher does on first install, on an update, or
# with the Editor's own dependency tools.
#
#   scripts/resolve-test/resolve-test.sh --hosts <max|gma|max+gma> --channel <unitypackage|git>
#                                        --platform <android|ios> [--max-from <unitypackage|upm>]
#                                        [--gma-from <openupm|unitypackage>] [--upgrade-from <version>]
#                                        [--editor] [--spm-off] [--work <dir>]
#
#   --hosts         host plugins to install: AppLovin MAX (brings Google's EDM4U), Google Mobile Ads
#                   (brings Unity's External Dependency Manager), or both
#   --channel       install this package from a .unitypackage built from the checkout, or by git URL
#                   (a file:// URL to the checkout's HEAD commit, or to a snapshot of the package
#                   folder when it has uncommitted changes)
#   --platform      android: resolve, build an APK, check the adapter and the SDK are in it.
#                   ios: export the Xcode project and check it; export again with Append and check
#                   again. On macOS, also build for the iOS Simulator, check the SDK
#                   framework is embedded, and launch the app.
#   --max-from      install AppLovin MAX from AppLovin's .unitypackage (default), or from AppLovin's
#                   Package Manager registry, where Google's EDM4U is a package too
#   --gma-from      install Google Mobile Ads from OpenUPM (default), or from Google's .unitypackage.
#                   The .unitypackage pins Unity's External Dependency Manager to a version of its own;
#                   when that is older than MIN_UNITY_EDM_IOS, the iOS build must stop with the
#                   package's message
#   --upgrade-from  first install an older version of this package through the same channel, build
#                   and check it, then update to this version and check again. iOS exports the update
#                   with Append over the older version's Xcode project. The older version is the
#                   package at that git tag when the tag exists; otherwise this package with its native
#                   adapters pinned to that version (they must be published)
#   --editor        install (or update) this package in the Editor window, not in batch mode, with the
#                   Editor's tools, and on Android check the resolver's automatic resolution and its
#                   Force Resolve menu item; see ResolveTest.EditorFlow. Needs a display (on Linux,
#                   xvfb-run is used when DISPLAY is not set)
#   --spm-off       iOS only: turn off Swift Package Manager Integration and expect the build to stop
#                   with the package's message
#
# Environment:
#   UNITY               Unity editor binary (default: the Unity Hub install of UNITY_VERSION)
#   UNITY_VERSION       default 6000.3.30f1
#   MAX_PLUGIN_VERSION  AppLovin MAX Unity plugin, a version such as 9.7.1, or "latest" (default 9.7.1)
#   GMA_PLUGIN_VERSION  Google Mobile Ads Unity plugin, a version such as 11.7.0, or "latest" (default 11.7.0)
#   UNITY_EDM_VERSION   pin Unity's External Dependency Manager, or "latest", as a publisher who updates it
#                       does; by default the version the Google Mobile Ads plugin asks for
#   IOS_SIMULATOR       simulator device type for the launch check (default: the first available iPhone)
#   GITHUB_TOKEN        optional, raises the GitHub API rate limit for the host plugin downloads
set -euo pipefail

# ── Mediation-specific values: the only lines that differ between the adapter repos ──
PACKAGE_NAME="${PACKAGE_NAME:-VelocityAdsMaxAdapter}"
ANDROID_ADAPTER_CLASS="com.applovin.mediation.adapters.VelocityAdsMediationAdapter"
# The oldest Unity External Dependency Manager the package accepts for iOS builds; empty if it has no minimum.
MIN_UNITY_EDM_IOS=""

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PACKAGE_DIR="$ROOT/Assets/$PACKAGE_NAME"
UNITY_VERSION="${UNITY_VERSION:-6000.3.30f1}"
UNITY="${UNITY:-/Applications/Unity/Hub/Editor/$UNITY_VERSION/Unity.app/Contents/MacOS/Unity}"
MAX_PLUGIN_VERSION="${MAX_PLUGIN_VERSION:-9.7.1}"
GMA_PLUGIN_VERSION="${GMA_PLUGIN_VERSION:-11.7.0}"
UNITY_EDM_VERSION="${UNITY_EDM_VERSION:-}"
SPM_OFF_MESSAGE="does not reference the Velocity Ads"
OLD_EDM_MESSAGE="iOS builds need Unity's External Dependency Manager"
APPLOVIN_REGISTRY="https://unity.packages.applovin.com/"

HOSTS="" CHANNEL="" PLATFORM="" MAX_FROM=unitypackage GMA_FROM=openupm UPGRADE_FROM="" EDITOR=0 SPM_OFF=0 WORK=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --hosts) HOSTS="$2"; shift 2 ;;
    --channel) CHANNEL="$2"; shift 2 ;;
    --platform) PLATFORM="$2"; shift 2 ;;
    --max-from) MAX_FROM="$2"; shift 2 ;;
    --gma-from) GMA_FROM="$2"; shift 2 ;;
    --upgrade-from) UPGRADE_FROM="$2"; shift 2 ;;
    --editor) EDITOR=1; shift ;;
    --spm-off) SPM_OFF=1; shift ;;
    --work) WORK="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
case "$HOSTS" in max|gma|max+gma) ;; *) echo "--hosts must be max, gma or max+gma" >&2; exit 2 ;; esac
case "$CHANNEL" in unitypackage|git) ;; *) echo "--channel must be unitypackage or git" >&2; exit 2 ;; esac
case "$PLATFORM" in android|ios) ;; *) echo "--platform must be android or ios" >&2; exit 2 ;; esac
case "$MAX_FROM" in unitypackage|upm) ;; *) echo "--max-from must be unitypackage or upm" >&2; exit 2 ;; esac
case "$GMA_FROM" in openupm|unitypackage) ;; *) echo "--gma-from must be openupm or unitypackage" >&2; exit 2 ;; esac
if [ "$SPM_OFF" = 1 ] && [ "$PLATFORM" != ios ]; then echo "--spm-off needs --platform ios" >&2; exit 2; fi
if [ "$SPM_OFF" = 1 ] && { [ -n "$UPGRADE_FROM" ] || [ "$EDITOR" = 1 ]; }; then
  echo "--spm-off cannot be combined with --upgrade-from or --editor" >&2; exit 2
fi
if [ -n "$UPGRADE_FROM" ] && ! [[ "$UPGRADE_FROM" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "--upgrade-from takes a version such as 0.13.0.0" >&2; exit 2
fi
[ -x "$UNITY" ] || { echo "Unity editor not found at $UNITY (set UNITY or UNITY_VERSION)" >&2; exit 2; }
has_host() { [[ "+$HOSTS+" == *"+$1+"* ]]; }

WORK="${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/resolve-test.XXXXXX")}"
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
PROJECT="$WORK/project"
LOGS="$WORK/logs"
rm -rf "$PROJECT" "$WORK/previous" "$WORK/build"
mkdir -p "$LOGS" "$WORK/downloads"
LABEL="$HOSTS / $CHANNEL / $PLATFORM"
if has_host max && [ "$MAX_FROM" = upm ]; then LABEL+=" / MAX from UPM"; fi
if has_host gma && [ "$GMA_FROM" = unitypackage ]; then LABEL+=" / GMA .unitypackage"; fi
if [ -n "$UPGRADE_FROM" ]; then LABEL+=" / update from $UPGRADE_FROM"; fi
if [ "$EDITOR" = 1 ]; then LABEL+=" / Editor window"; fi
if [ "$SPM_OFF" = 1 ]; then LABEL+=" / SPM off"; fi
echo "▶ $LABEL, Unity $("$UNITY" -version 2>/dev/null || echo "$UNITY_VERSION"), work dir $WORK"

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

# Runs Unity with its Editor window; ResolveTest.EditorFlow starts by itself (RESOLVE_EDITOR_FLOW)
# and exits the Editor. No -executeMethod: the dependency managers look for it on the command line and
# then do not behave as they do for a user. An Editor that hangs is stopped after 30 minutes.
unity_editor() {
  local name="$1"; shift
  local log="$LOGS/$name.log"
  local launcher=()
  if [ "$(uname)" = Linux ] && [ -z "${DISPLAY:-}" ]; then launcher=(xvfb-run -a); fi
  if command -v timeout > /dev/null; then launcher=(timeout -k 30 1800 ${launcher[@]+"${launcher[@]}"}); fi
  echo "  unity (Editor window): $name"
  if ! ${launcher[@]+"${launcher[@]}"} "$UNITY" -logFile "$log" "$@"; then
    echo "::group::end of $log"; tail -n 80 "$log"; echo "::endgroup::"
    grep 'RESOLVE-TEST: EditorFlow' "$log" | grep -v 'open windows' || true
    return 1
  fi
  grep 'RESOLVE-TEST: EditorFlow' "$log" | grep -v 'open windows' \
    | sed -e 's/^RESOLVE-TEST: EditorFlow: AUTO-RESOLUTION-MISSED: /⚠️  automatic resolution missed the package: /' -e 's/^RESOLVE-TEST: /    /'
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
# comes from OpenUPM or from Google's .unitypackage; Unity's External Dependency Manager from the
# Unity registry; AppLovin MAX from AppLovin's .unitypackage or AppLovin's registry.
GMA_RESOLVED="" GMA_PACKAGE="" EDM_RESOLVED="" MAX_RESOLVED="" MAX_UPM=""
if has_host gma && [ "$GMA_FROM" = openupm ]; then
  GMA_RESOLVED="$GMA_PLUGIN_VERSION"
  if [ "$GMA_RESOLVED" = latest ]; then
    GMA_RESOLVED=$(curl -fsSL https://package.openupm.com/com.google.ads.mobile | json_get dist-tags latest)
  fi
elif has_host gma; then
  if [ "$GMA_PLUGIN_VERSION" = latest ]; then
    release=$(github_api repos/googleads/googleads-mobile-unity/releases/latest)
  else
    release=$(github_api "repos/googleads/googleads-mobile-unity/releases/tags/v$GMA_PLUGIN_VERSION")
  fi
  asset_url=$(printf '%s' "$release" | python3 -I -c 'import json,sys
assets=[a for a in json.load(sys.stdin)["assets"] if a["name"].startswith("GoogleMobileAds-") and a["name"].endswith(".unitypackage")]
if len(assets)!=1: sys.exit("expected one GoogleMobileAds .unitypackage asset, found %d" % len(assets))
print(assets[0]["browser_download_url"])')
  GMA_PACKAGE="$WORK/downloads/$(basename "$asset_url")"
  curl -fsSL -o "$GMA_PACKAGE" "$asset_url"
  GMA_RESOLVED="$(basename "$asset_url")"
  # On the first Editor load, the plugin's installer writes the External Dependency Manager version
  # it requires into the manifest. It runs from a delayed Editor callback, which batch mode with
  # -quit never reaches, so write the same version here.
  EDM_RESOLVED=$(python3 -I - "$GMA_PACKAGE" <<'PY'
import re, sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as tar:
    members = {m.name: m for m in tar.getmembers()}
    for name, member in members.items():
        if not name.endswith("/pathname"):
            continue
        if not tar.extractfile(member).read().decode().strip().endswith("/EdmDependencyInstaller.cs"):
            continue
        source = tar.extractfile(members[name[: -len("pathname")] + "asset"]).read().decode()
        match = re.search(r'EdmPackageVersion\s*=\s*"([^"]+)"', source)
        if match:
            print(match.group(1))
            sys.exit(0)
sys.exit("EdmDependencyInstaller.cs with EdmPackageVersion not found in the Google Mobile Ads .unitypackage")
PY
)
  echo "  Google Mobile Ads .unitypackage pins Unity EDM $EDM_RESOLVED"
fi
if [ -n "$UNITY_EDM_VERSION" ]; then
  EDM_RESOLVED="$UNITY_EDM_VERSION"
  if [ "$EDM_RESOLVED" = latest ]; then
    EDM_RESOLVED=$(curl -fsSL https://packages.unity.com/com.unity.external-dependency-manager | json_get dist-tags latest)
  fi
fi
if has_host max && [ "$MAX_FROM" = upm ]; then
  MAX_UPM="$MAX_PLUGIN_VERSION"
  if [ "$MAX_UPM" = latest ]; then
    MAX_UPM=$(curl -fsSL "${APPLOVIN_REGISTRY}com.applovin.mediation.ads" | json_get dist-tags latest)
  fi
  MAX_RESOLVED="com.applovin.mediation.ads@$MAX_UPM (UPM)"
fi
# The registries and versions AppLovin's installer and Integration Manager write
# (AppLovinPluginMigrationHelper): AppLovin's registry for the plugin, OpenUPM for Google's EDM4U.
python3 -I - "$PROJECT/Packages/manifest.json" "$([ "$GMA_FROM" = openupm ] && echo "$GMA_RESOLVED")" "$EDM_RESOLVED" "$MAX_UPM" "$APPLOVIN_REGISTRY" <<'PY'
import json, sys
manifest_path, gma, edm, max_upm, applovin_registry = sys.argv[1:]
m = json.load(open(manifest_path))
deps = m["dependencies"]
deps["com.unity.ugui"] = "2.0.0"
registries = m.setdefault("scopedRegistries", [])

def registry(name, url, scopes):
    for r in registries:
        if r["url"].rstrip("/") == url.rstrip("/"):
            r["scopes"] += [s for s in scopes if s not in r["scopes"]]
            return
    registries.append({"name": name, "url": url, "scopes": scopes})

if gma:
    registry("OpenUPM", "https://package.openupm.com", ["com.google"])
    deps["com.google.ads.mobile"] = gma
if max_upm:
    registry("AppLovin MAX Unity", applovin_registry,
             ["com.applovin.mediation.ads", "com.applovin.mediation.adapters", "com.applovin.mediation.dsp"])
    registry("package.openupm.com", "https://package.openupm.com", ["com.google.external-dependency-manager"])
    deps["com.applovin.mediation.ads"] = max_upm
if edm:
    deps["com.unity.external-dependency-manager"] = edm
if not registries:
    del m["scopedRegistries"]
json.dump(m, open(manifest_path, "w"), indent=2)
PY

# ── 2. Host plugins ──
opened=0
if has_host max && [ "$MAX_FROM" = unitypackage ]; then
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
  opened=1
fi
if [ -n "$GMA_PACKAGE" ]; then
  unity import-gma -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -importPackage "$GMA_PACKAGE"
  opened=1
fi
if [ "$opened" = 0 ]; then
  unity open -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET"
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
# Unity's manager takes over from Google's when both are installed.
if "com.unity.external-dependency-manager" in deps:
    print("Unity EDM " + deps["com.unity.external-dependency-manager"]["version"])
elif "com.google.external-dependency-manager" in deps:
    print("EDM4U " + deps["com.google.external-dependency-manager"]["version"] + " (package)")
else:
    # EDM4U imported from a .unitypackage keeps its DLLs in Assets/ExternalDependencyManager/Editor/<version>/.
    editor = p / "Assets" / "ExternalDependencyManager" / "Editor"
    versions = [d.name for d in editor.glob("*") if d.is_dir() and re.fullmatch(r"[\d.]+", d.name)]
    print("EDM4U " + max(versions, key=lambda v: [int(x) for x in v.split(".")]) if versions else "no dependency manager found")
PY
)
echo "  hosts: ${MAX_RESOLVED:+MAX $MAX_RESOLVED }${GMA_RESOLVED:+GMA $GMA_RESOLVED }· $EDM_IN_PROJECT"

# An iOS build with Unity's External Dependency Manager older than the package's minimum must stop
# with the package's message.
EXPECT_OLD_EDM=0
if [ "$PLATFORM" = ios ] && [ -n "$MIN_UNITY_EDM_IOS" ] && [[ "$EDM_IN_PROJECT" == "Unity EDM "* ]]; then
  EXPECT_OLD_EDM=$(python3 -I -c 'import sys
v=lambda t: [int(x) for x in t.split("-")[0].split(".")]
print(1 if v(sys.argv[1]) < v(sys.argv[2]) else 0)' "${EDM_IN_PROJECT#Unity EDM }" "$MIN_UNITY_EDM_IOS")
fi
if [ "$EXPECT_OLD_EDM" = 1 ] && { [ -n "$UPGRADE_FROM" ] || [ "$EDITOR" = 1 ]; }; then
  echo "❌ ${EDM_IN_PROJECT} is older than $MIN_UNITY_EDM_IOS, so iOS builds stop; --upgrade-from and --editor need a newer one"
  exit 1
fi

# ── 4. This package: helpers ──
CHECK="python3 -I $HERE/check-build.py"
DEPS_FILE_NAME=$(basename "$(ls "$PACKAGE_DIR"/Editor/*Dependencies.xml)")
UPM_NAME=$(json_get name < "$PACKAGE_DIR/package.json")
android_spec() { python3 -I -c 'import sys, xml.etree.ElementTree as ET
print(ET.parse(sys.argv[1]).getroot().find("./androidPackages/androidPackage").get("spec"))' "$1/Editor/$DEPS_FILE_NAME"; }
git_url() { echo "git+file://$1?path=Assets/$PACKAGE_NAME#$(git -C "$1" rev-parse HEAD)"; }
commit_snapshot() {
  git -C "$1" init -q
  git -C "$1" add -A
  git -C "$1" -c user.name=resolve-test -c user.email=resolve-test@invalid commit -q -m "$2"
}

# The .unitypackage of the package under <root>/Assets/$PACKAGE_NAME.
pack() {
  local root="$1" out="$2"
  if [ "$root" = "$ROOT" ]; then
    PACKAGE_NAME="$PACKAGE_NAME" "$ROOT/scripts/pack-unitypackage.sh" "$out" >/dev/null
  else
    mkdir -p "$root/scripts"
    cp "$ROOT/scripts/pack-unitypackage.sh" "$root/scripts/"
    PACKAGE_NAME="$PACKAGE_NAME" "$root/scripts/pack-unitypackage.sh" "$out" >/dev/null
  fi
}

# Installs the package under <root> in batch mode, as the publisher does with the Editor closed:
# import the .unitypackage, or point the manifest's entry at the git URL.
install_batch() {
  local root="$1" name="$2"
  if [ "$CHANNEL" = unitypackage ]; then
    pack "$root" "$WORK/downloads/$PACKAGE_NAME-$name.unitypackage"
    unity "import-package-$name" -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" \
      -importPackage "$WORK/downloads/$PACKAGE_NAME-$name.unitypackage"
  else
    python3 -I - "$PROJECT/Packages/manifest.json" "$UPM_NAME" "$(git_url "$root")" <<'PY'
import json, sys
path, name, url = sys.argv[1:]
m = json.load(open(path))
m["dependencies"][name] = url
json.dump(m, open(path, "w"), indent=2)
PY
    unity "open-package-$name" -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET"
  fi
}

# Installs the package under <root> in the Editor window with the Editor's tools, resolves, and
# builds (ResolveTest.EditorFlow). The build output goes to RESOLVE_OUT.
install_and_build_in_editor() {
  local root="$1" name="$2"
  local env=(RESOLVE_PLATFORM="$PLATFORM" RESOLVE_EXPECT_SPEC="$(android_spec "$root/Assets/$PACKAGE_NAME")"
             RESOLVE_EXPECT_VERSION="$(json_get version < "$root/Assets/$PACKAGE_NAME/package.json")")
  if [ "$CHANNEL" = unitypackage ]; then
    pack "$root" "$WORK/downloads/$PACKAGE_NAME-$name.unitypackage"
    env+=(RESOLVE_INSTALL_UNITYPACKAGE="$WORK/downloads/$PACKAGE_NAME-$name.unitypackage"
          RESOLVE_DEPS_FILE="Assets/$PACKAGE_NAME/Editor/$DEPS_FILE_NAME")
  else
    env+=(RESOLVE_INSTALL_GIT="$(git_url "$root")" RESOLVE_DEPS_FILE="Packages/$UPM_NAME/Editor/$DEPS_FILE_NAME")
  fi
  (
    export "${env[@]}" RESOLVE_EDITOR_FLOW=1 RESOLVE_OUT="$OUT" RESOLVE_IOS_SDK="${IOS_SDK:-}" RESOLVE_IOS_APPEND="${IOS_APPEND:-}"
    unity_editor "editor-flow-$name" -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET"
  )
}

# Installs and builds the package under <root>, in batch mode or in the Editor window.
install_and_build() {
  local root="$1" name="$2"
  if [ "$EDITOR" = 1 ] && [ "$name" = current ]; then
    install_and_build_in_editor "$root" "$name"
    return
  fi
  install_batch "$root" "$name"
  if [ "$PLATFORM" = android ]; then
    # The older version's build only puts the project in the state an update starts from, so it skips
    # R8: Velocity SDK 0.13 and older lack the -dontwarn rules that the Google Mobile Ads plugin's
    # Next-Gen wrapper needs. The build after the update keeps R8 on.
    RESOLVE_OUT="$OUT" RESOLVE_MINIFY="$([ "$name" = previous ] && echo 0 || echo 1)" \
      unity "build-android-$name" -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.Android
  else
    RESOLVE_OUT="$OUT" RESOLVE_IOS_SDK="$IOS_SDK" RESOLVE_IOS_APPEND="${IOS_APPEND:-}" \
      unity "build-ios-$name" -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.IOS
  fi
}

# The older version for --upgrade-from, laid out like this repo under $WORK/previous, and committed
# there for the git channel.
PREVIOUS=""
if [ -n "$UPGRADE_FROM" ]; then
  PREVIOUS="$WORK/previous"
  mkdir -p "$PREVIOUS/Assets"
  if git -C "$ROOT" rev-parse -q --verify "refs/tags/$UPGRADE_FROM^{commit}" >/dev/null \
     && git -C "$ROOT" cat-file -e "$UPGRADE_FROM:Assets/$PACKAGE_NAME" 2>/dev/null; then
    git -C "$ROOT" archive "$UPGRADE_FROM" -- "Assets/$PACKAGE_NAME" "Assets/$PACKAGE_NAME.meta" | tar -x -C "$PREVIOUS"
    echo "  older version: the package at tag $UPGRADE_FROM"
  else
    # No release of this package at that version: this package with its native adapters, Unity
    # package version and dependencies file pinned to it. Same files and GUIDs, older native code.
    cp -R "$PACKAGE_DIR" "$PACKAGE_DIR.meta" "$PREVIOUS/Assets/"
    python3 -I - "$PREVIOUS/Assets/$PACKAGE_NAME" "$DEPS_FILE_NAME" "$UPGRADE_FROM" <<'PY'
import json, re, sys
from pathlib import Path
package, deps_name, version = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
a, b, c, d = (int(x) for x in version.split("."))
encoded = f"{int(f'{a}{b:02d}{c:02d}{d:02d}')}.0.0"  # the Swift package tag and Unity package version
deps = package / "Editor" / deps_name
text = deps.read_text()
text, n_android = re.subn(r'(spec="io\.velocity:[\w-]+:)\[[^\]]+\]"', rf'\g<1>[{version}]"', text)
text, n_swift = re.subn(r'(<remoteSwiftPackage [^>]*version=")[^"]+"', rf'\g<1>{encoded}"', text)
if (n_android, n_swift) != (1, 1):
    sys.exit(f"expected one Android and one Swift package in {deps}, rewrote {n_android} and {n_swift}")
deps.write_text(text)
manifest = package / "package.json"
m = json.loads(manifest.read_text())
m["version"] = encoded
manifest.write_text(json.dumps(m, indent=2) + "\n")
PY
    echo "  older version: this package with native adapters $UPGRADE_FROM (no tag $UPGRADE_FROM in this repo)"
  fi
  if [ "$CHANNEL" = git ]; then commit_snapshot "$PREVIOUS" "$UPGRADE_FROM"; fi
fi

# This version. The git channel installs the checkout's HEAD commit; when the package folder has
# uncommitted changes, a commit of the folder as it is, in a repo under $WORK/current.
CURRENT="$ROOT"
if [ "$CHANNEL" = git ] && [ -n "$(git -C "$ROOT" status --porcelain -- "Assets/$PACKAGE_NAME" "Assets/$PACKAGE_NAME.meta")" ]; then
  CURRENT="$WORK/current"
  rm -rf "$CURRENT"
  mkdir -p "$CURRENT/Assets"
  cp -R "$PACKAGE_DIR" "$PACKAGE_DIR.meta" "$CURRENT/Assets/"
  commit_snapshot "$CURRENT" "uncommitted changes"
  echo "  Assets/$PACKAGE_NAME has uncommitted changes: installing a snapshot of the folder"
fi

# ── 5. Android ──
if [ "$PLATFORM" = android ]; then
  OUT="$WORK/build/resolve-test.apk"
  if [ -n "$PREVIOUS" ]; then
    install_and_build "$PREVIOUS" previous
    $CHECK android "$PREVIOUS/Assets/$PACKAGE_NAME" "$PROJECT" "$OUT" "$ANDROID_ADAPTER_CLASS"
    rm -f "$OUT"
    echo "  updating to this version"
  fi
  install_and_build "$CURRENT" current
  # After an update, the older native adapter must be gone from the template and from the APK
  # (unless both versions pin the same one).
  $CHECK android "$PACKAGE_DIR" "$PROJECT" "$OUT" "$ANDROID_ADAPTER_CLASS" ${PREVIOUS:+"$PREVIOUS/Assets/$PACKAGE_NAME"}
  echo "✅ $LABEL passed"
  exit 0
fi

# ── 6. iOS ──
OUT="$WORK/build/ios"
EXPECTED_MESSAGE="" REASON=""
if [ "$SPM_OFF" = 1 ]; then
  EXPECTED_MESSAGE="$SPM_OFF_MESSAGE" REASON="Swift Package Manager Integration off"
elif [ "$EXPECT_OLD_EDM" = 1 ]; then
  EXPECTED_MESSAGE="$OLD_EDM_MESSAGE" REASON="${EDM_IN_PROJECT}, older than $MIN_UNITY_EDM_IOS"
fi
if [ -n "$EXPECTED_MESSAGE" ]; then
  install_batch "$CURRENT" current
  if RESOLVE_OUT="$OUT" unity build-ios -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.IOS; then
    echo "❌ the iOS build succeeded with $REASON; it should have stopped"
    exit 1
  fi
  if ! grep -q "$EXPECTED_MESSAGE" "$LOGS/build-ios.log"; then
    echo "❌ the iOS build failed, but not with the package's message (\"$EXPECTED_MESSAGE\")"
    exit 1
  fi
  echo "✅ with $REASON, the iOS build stopped with the package's message"
  echo "✅ $LABEL passed"
  exit 0
fi

SIM=0
[ "$(uname)" = Darwin ] && command -v xcodebuild >/dev/null && SIM=1
IOS_SDK=$([ "$SIM" = 1 ] && echo simulator || echo device)
if [ -n "$PREVIOUS" ]; then
  install_and_build "$PREVIOUS" previous
  $CHECK ios "$PREVIOUS/Assets/$PACKAGE_NAME" "$OUT"
  # The publisher's update: the new version exported with Append over the older version's project.
  echo "  updating to this version, exported with Append over the older version's Xcode project"
  IOS_APPEND=1 install_and_build "$CURRENT" current
  $CHECK ios "$PACKAGE_DIR" "$OUT"
else
  install_and_build "$CURRENT" current
  $CHECK ios "$PACKAGE_DIR" "$OUT"

  # A second export with Append runs every build step again on the same project. Info.plist must not
  # change, and the project checks must still pass: one reference to the adapter, no ID twice. (The
  # dependency manager re-adds Swift packages with new object IDs on every export, so the project
  # file itself changes.)
  before=$(shasum < "$OUT/Info.plist")
  RESOLVE_OUT="$OUT" RESOLVE_IOS_SDK="$IOS_SDK" RESOLVE_IOS_APPEND=1 unity build-ios-append -projectPath "$PROJECT" -buildTarget "$BUILD_TARGET" -executeMethod ResolveTest.IOS
  if [ "$before" != "$(shasum < "$OUT/Info.plist")" ]; then
    echo "❌ an Append export changed Info.plist"
    exit 1
  fi
  echo "✅ an Append export leaves Info.plist unchanged"
  $CHECK ios "$PACKAGE_DIR" "$OUT"
fi

if [ "$SIM" = 0 ]; then
  echo "✅ $LABEL passed (export checks only: the Simulator build needs macOS and Xcode)"
  exit 0
fi

# ── 7. Simulator build and launch ──
DERIVED="$WORK/build/DerivedData"
echo "  xcodebuild: Unity-iPhone for the iOS Simulator"
if ! xcodebuild -project "$OUT/Unity-iPhone.xcodeproj" -scheme Unity-iPhone -configuration Release \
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
# A framework that is linked but not embedded crashes the app at launch ("Library not loaded"). A
# freshly booted Simulator sometimes stops an app for its own reasons, so a second launch decides.
running_after_launch() {
  xcrun simctl launch "$UDID" "$BUNDLE_ID" > "$LOGS/launch-$1.txt"
  sleep 15
  # Not a pipe into grep -q: grep exits at the match, and pipefail turns the broken pipe into a failure.
  xcrun simctl spawn "$UDID" launchctl list > "$LOGS/processes-$1.txt"
  grep -q "UIKitApplication:$BUNDLE_ID" "$LOGS/processes-$1.txt"
}
if running_after_launch 1; then
  echo "✅ the app is still running 15 seconds after launch"
elif running_after_launch 2; then
  echo "⚠️  the app was not running 15 seconds after the first launch"
  echo "✅ the app is still running 15 seconds after a second launch"
else
  echo "❌ the app is not running 15 seconds after launch, twice"
  find ~/Library/Logs/DiagnosticReports -newer "$LOGS/launch-1.txt" -name '*.ips' -exec grep -l "$BUNDLE_ID" {} + 2>/dev/null \
    | xargs -I{} head -c 3000 {} 2>/dev/null || true
  exit 1
fi
echo "✅ $LABEL passed"
