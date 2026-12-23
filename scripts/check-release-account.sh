#!/usr/bin/env bash
# Checks that the release account can publish, and that GitHub will show the tag it signs as Verified:
# the signing key has to be on the account, and the tagger email has to be a verified email of it.
#
#   scripts/check-release-account.sh <owner/repo>
#
# Reads GH_TOKEN, GPG_SIGNING_KEY_ID and GPG_TAGGER_EMAIL from the environment. Needs gh.
set -euo pipefail

REPO="${1:?usage: check-release-account.sh <owner/repo>}"

for name in GH_TOKEN GPG_SIGNING_KEY_ID GPG_TAGGER_EMAIL; do
  [ -n "${!name:-}" ] || { echo "❌ $name is not set"; exit 1; }
done

LOGIN=$(gh api user --jq .login)
if [ "$(gh api "repos/$REPO" --jq '.permissions.push')" != "true" ]; then
  echo "❌ $LOGIN has no write access to $REPO"
  exit 1
fi
echo "✅ $LOGIN can write to $REPO"

# GitHub lists 16-digit key IDs. The secret may hold a full fingerprint, a 0x prefix or a trailing "!".
KEY=$(tr -d ' !\n' <<<"$GPG_SIGNING_KEY_ID" | tr '[:lower:]' '[:upper:]')
KEY="${KEY#0X}"
if [ "${#KEY}" -lt 16 ]; then
  echo "❌ GPG_SIGNING_KEY_ID must be a long key ID (16 digits) or a fingerprint"
  exit 1
fi
KEY="${KEY: -16}"

# Signing with a primary key's ID uses one of its signing subkeys, so match the whole key.
MATCH=$(gh api "users/$LOGIN/gpg_keys" --paginate | jq -s --arg key "$KEY" \
  'add | map(select(.revoked | not) | select(([.key_id] + [.subkeys[].key_id]) | index($key)))')
if [ "$(jq length <<<"$MATCH")" = 0 ]; then
  echo "❌ The signing key is not on the GitHub account $LOGIN, so the tag would show as Unverified"
  exit 1
fi
if [ "$(jq --arg email "$GPG_TAGGER_EMAIL" 'any(.[].emails[]; .verified and (.email | ascii_downcase) == ($email | ascii_downcase))' <<<"$MATCH")" != "true" ]; then
  echo "❌ GPG_TAGGER_EMAIL is not a verified email of $LOGIN on the signing key, so the tag would show as Unverified"
  exit 1
fi
echo "✅ GitHub will show tags signed by $LOGIN as Verified"
