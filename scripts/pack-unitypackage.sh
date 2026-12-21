#!/usr/bin/env bash
# Builds the .unitypackage from the files in the package folder and their .meta files. No Unity install
# needed. Like Unity, it skips hidden files (.DS_Store) and names ending in ~ (Samples~, Documentation~).
#
#   scripts/pack-unitypackage.sh <output.unitypackage>   pack
#   scripts/pack-unitypackage.sh --check                 only check the .meta files
#
# A .unitypackage is a gzipped tar with one directory per asset, named by the asset's GUID:
#   <guid>/asset       the file (absent for folders)
#   <guid>/asset.meta  the .meta file
#   <guid>/pathname    the path the asset is imported to
set -euo pipefail

# The workflows set PACKAGE_NAME; the default is for local runs.
PACKAGE_DIR="Assets/${PACKAGE_NAME:-VelocityAdsMaxAdapter}"

# A relative output path is relative to where the script was run from.
CALLER_PWD=$PWD
cd "$(dirname "$0")/.."

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <output.unitypackage> | --check" >&2
  exit 2
fi

# The package folder itself, then everything under it except .meta files, in a stable order.
assets=$( { echo "$PACKAGE_DIR"; find "$PACKAGE_DIR" -mindepth 1 \( -name '.*' -o -name '*~' \) -prune -o ! -name '*.meta' -print; } | LC_ALL=C sort)

errors=0
guids=""
while IFS= read -r path; do
  meta="$path.meta"
  if [ ! -f "$meta" ]; then
    echo "❌ Missing .meta: $path" >&2
    errors=$((errors + 1))
    continue
  fi
  guid=$(awk '/^guid:/ {print $2}' "$meta")
  if ! echo "$guid" | grep -qE '^[0-9a-f]{32}$'; then
    echo "❌ No valid guid in $meta" >&2
    errors=$((errors + 1))
    continue
  fi
  guids="$guids$guid $path"$'\n'
done <<< "$assets"

# A .meta file without its asset is left behind by a rename or delete.
while IFS= read -r meta; do
  if [ ! -e "${meta%.meta}" ]; then
    echo "❌ Orphan .meta: $meta" >&2
    errors=$((errors + 1))
  fi
done < <(find "$PACKAGE_DIR" -mindepth 1 \( -name '.*' -o -name '*~' \) -prune -o -name '*.meta' -print; echo "$PACKAGE_DIR.meta")

duplicates=$(printf '%s' "$guids" | awk 'NF {print $1}' | sort | uniq -d)
if [ -n "$duplicates" ]; then
  echo "❌ Duplicate GUIDs: $duplicates" >&2
  errors=$((errors + 1))
fi

if [ "$errors" -gt 0 ]; then
  echo "❌ $errors .meta problem(s)" >&2
  exit 1
fi
echo "✅ $(printf '%s' "$guids" | grep -c .) assets, every one with a unique GUID"

[ "$1" = "--check" ] && exit 0

output="$1"
case "$output" in /*) ;; *) output="$CALLER_PWD/$output" ;; esac

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT

while read -r guid path; do
  [ -n "$guid" ] || continue
  mkdir "$staging/$guid"
  cp "$path.meta" "$staging/$guid/asset.meta"
  printf '%s' "$path" > "$staging/$guid/pathname"
  if [ -f "$path" ]; then
    cp "$path" "$staging/$guid/asset"
  fi
done <<< "$guids"

mkdir -p "$(dirname "$output")"
(cd "$staging" && COPYFILE_DISABLE=1 tar -czf "$output" -- *)
echo "✅ Wrote $output"
