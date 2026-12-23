#!/usr/bin/env bash
# Checks that the release account can publish to the repository, and that GitHub will show a tag
# it signs as Verified.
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

# Compare by long key ID.
KEY=$(tr -d ' !\n' <<<"$GPG_SIGNING_KEY_ID" | tr '[:lower:]' '[:upper:]')
KEY="${KEY#0X}"
if [ "${#KEY}" -lt 16 ]; then
  echo "❌ The signing key ID is not valid"
  exit 1
fi
KEY="${KEY: -16}"

# A key matches through its primary key or any of its subkeys.
MATCH=$(gh api "users/$LOGIN/gpg_keys" --paginate | jq -s --arg key "$KEY" \
  'add | map(select(.revoked | not) | select(([.key_id] + [.subkeys[].key_id]) | index($key)))')
if [ "$(jq length <<<"$MATCH")" = 0 ]; then
  echo "❌ GitHub would show the tag as Unverified: the signing key is not on the account $LOGIN"
  exit 1
fi
if [ "$(jq --arg email "$GPG_TAGGER_EMAIL" 'any(.[].emails[]; .verified and (.email | ascii_downcase) == ($email | ascii_downcase))' <<<"$MATCH")" != "true" ]; then
  echo "❌ GitHub would show the tag as Unverified: the tagger email is not verified for that key on $LOGIN"
  exit 1
fi
echo "✅ GitHub will show tags signed by $LOGIN as Verified"
