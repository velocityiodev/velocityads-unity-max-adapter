#!/usr/bin/env bash
# Checks that a release branch has a pull request to main that is approved and can be merged, so
# that only reviewed code is published and the merge after the release cannot get stuck.
#
#   scripts/check-release-pr.sh <owner/repo> <branch> <commit>
#
# Writes number=<PR number> to GITHUB_OUTPUT when it is set. Needs gh.
set -euo pipefail

USAGE="usage: check-release-pr.sh <owner/repo> <branch> <commit>"
REPO="${1:?$USAGE}"
BRANCH="${2:?$USAGE}"
COMMIT="${3:?$USAGE}"

# GitHub works out whether a pull request can be merged in the background, and says UNKNOWN until then.
for attempt in 1 2 3 4 5 6; do
  PRS=$(gh pr list -R "$REPO" --head "$BRANCH" --base main --state open \
    --json number,isCrossRepository,isDraft,headRefOid,reviewDecision,mergeable,mergeStateStatus \
    --jq 'map(select(.isCrossRepository | not))')
  [ "$(jq -r '.[0].mergeable' <<<"$PRS")" = "UNKNOWN" ] || break
  [ "$attempt" = 6 ] || sleep "${RETRY_SECONDS:-10}"
done

if [ "$(jq length <<<"$PRS")" != 1 ]; then
  echo "❌ Expected one open pull request from $BRANCH to main, found $(jq length <<<"$PRS")"
  exit 1
fi

field() { jq -r ".[0].$1" <<<"$PRS"; }
NUMBER=$(field number)
errors=0
fail() { echo "❌ Pull request #$NUMBER $1"; errors=1; }

[ "$(field isDraft)" = "false" ] || fail "is a draft"
[ "$(field headRefOid)" = "$COMMIT" ] || fail "is at $(field headRefOid), but this run is for $COMMIT. Start a new run."
[ "$(field reviewDecision)" = "APPROVED" ] || fail "is not approved"
case "$(field mergeable)" in
  MERGEABLE) ;;
  CONFLICTING) fail "has conflicts with main" ;;
  *) fail "cannot be checked for conflicts yet. Try again in a minute." ;;
esac
if [ "$errors" = 0 ] && [ "$(field mergeStateStatus)" = "BLOCKED" ]; then
  fail "is blocked by the branch rules, for example an unresolved review thread"
fi
[ "$errors" = 0 ] || exit 1

echo "✅ Pull request #$NUMBER is approved and can be merged"
echo "number=$NUMBER" >> "${GITHUB_OUTPUT:-/dev/null}"
