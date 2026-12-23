#!/usr/bin/env bash
# Tests check-release-pr.sh and check-release-account.sh against canned gh answers.
#
#   scripts/check-release.test.sh
set -euo pipefail
cd "$(dirname "$0")"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Stands in for gh: answers from the FAKE_* variables and applies the caller's --jq filter.
cat > "$TMP/gh" <<'FAKE'
#!/usr/bin/env bash
filter=.
args=("$@")
for ((i = 0; i < $#; i++)); do
  if [ "${args[i]}" = "--jq" ]; then filter="${args[i + 1]}"; fi
done
case "$1 $2" in
  "pr list") jq -c "$filter" <<<"$FAKE_PRS" ;;
  "api user") jq -r "$filter" <<<'{"login":"release-bot"}' ;;
  "api repos/"*) jq -r "$filter" <<<"{\"permissions\":{\"push\":${FAKE_PUSH:-true}}}" ;;
  "api users/release-bot/gpg_keys") echo "$FAKE_KEYS" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$TMP/gh"
export PATH="$TMP:$PATH" GH_TOKEN=test RETRY_SECONDS=0

failures=0
# expect <exit code> <text in the output> <test name> <command...>
expect() {
  local code="$1" text="$2" name="$3" out rc=0
  shift 3
  out=$("$@" 2>&1) || rc=$?
  if [ "$rc" = "$code" ] && grep -qF -- "$text" <<<"$out"; then
    echo "✅ $name"
  else
    echo "❌ $name: expected exit $code with '$text', got exit $rc:"
    echo "$out"
    failures=$((failures + 1))
  fi
}

# ── check-release-pr.sh ─────────────────────────────────────────────────────
READY='{"number":7,"isCrossRepository":false,"isDraft":false,"headRefOid":"abc","reviewDecision":"APPROVED","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN"}'
pr() { # pr <exit code> <text> <test name> <changes to the ready pull request, or "none">
  local prs="[]"
  [ "$4" = "none" ] || prs=$(jq -c "[. + $4]" <<<"$READY")
  FAKE_PRS="$prs" expect "$1" "$2" "pull request: $3" ./check-release-pr.sh owner/repo release/1.2.3.4 abc
}
pr 0 "#7 is approved and can be merged" "ready" '{}'
pr 0 "can be merged" "a failing check that is not required" '{mergeStateStatus:"UNSTABLE"}'
pr 1 "found 0" "none" none
pr 1 "found 0" "from a fork" '{isCrossRepository:true}'
pr 1 "is a draft" "draft" '{isDraft:true}'
pr 1 "Start a new run" "newer commit" '{headRefOid:"def"}'
pr 1 "is not approved" "not approved" '{reviewDecision:"REVIEW_REQUIRED",mergeStateStatus:"BLOCKED"}'
pr 1 "is not approved" "changes requested" '{reviewDecision:"CHANGES_REQUESTED",mergeStateStatus:"BLOCKED"}'
pr 1 "has conflicts" "conflicts" '{mergeable:"CONFLICTING",mergeStateStatus:"DIRTY"}'
pr 1 "Try again" "conflicts not known yet" '{mergeable:"UNKNOWN"}'
pr 1 "blocked by the branch rules" "approved but blocked" '{mergeStateStatus:"BLOCKED"}'

# ── check-release-account.sh ────────────────────────────────────────────────
export FAKE_KEYS='[
  {"key_id":"1111111111111111","revoked":false,
   "emails":[{"email":"release@example.com","verified":true},{"email":"other@example.com","verified":false}],
   "subkeys":[{"key_id":"2222222222222222"}]},
  {"key_id":"3333333333333333","revoked":true,
   "emails":[{"email":"release@example.com","verified":true}],"subkeys":[]}
]'
account() { # account <exit code> <text> <test name> <key ID> <email> [VAR=value...]
  local code="$1" text="$2" name="$3" key="$4" email="$5"
  shift 5
  expect "$code" "$text" "account: $name" env GPG_SIGNING_KEY_ID="$key" GPG_TAGGER_EMAIL="$email" "$@" ./check-release-account.sh owner/repo
}
account 0 "as Verified" "subkey" 2222222222222222 release@example.com
account 0 "as Verified" "primary key" 0x1111111111111111 Release@Example.com
account 0 "as Verified" "fingerprint" 'aaaaaaaaaaaaaaaaaaaaaaaa2222222222222222!' release@example.com
account 1 "tagger email is not verified" "unverified email" 2222222222222222 other@example.com
account 1 "tagger email is not verified" "unknown email" 2222222222222222 nobody@example.com
account 1 "signing key is not on the account" "unknown key" 4444444444444444 release@example.com
account 1 "signing key is not on the account" "revoked key" 3333333333333333 release@example.com
account 1 "signing key ID is not valid" "short key ID" 2222 release@example.com
account 1 "no write access" "no write access" 2222222222222222 release@example.com FAKE_PUSH=false
account 1 "GPG_TAGGER_EMAIL is not set" "no email" 2222222222222222 ""

if [ "$failures" != 0 ]; then
  echo "❌ $failures test(s) failed"
  exit 1
fi
echo "✅ All tests passed"
