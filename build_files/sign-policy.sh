#!/bin/bash
# sign-policy.sh <policy.json> <public key path> <image repo>
# Adds a cosign (sigstore) signature requirement for <image repo> to an existing
# containers policy.json without touching the entries already in it. The base image
# (Universal Blue) ships a policy whose default is "reject" and whose docker transport
# accepts everything; we add our repository as a signed scope, so bootc verifies
# rig-os updates against our key. Fails if the base policy no longer looks like that,
# or if the key file is missing, so a surprise upstream change breaks the build loudly.
set -euo pipefail
policy="$1"; key="$2"; repo="$3"
[ -f "$key" ] || { echo "sign-policy: public key $key is missing" >&2; exit 1; }
jq -e '.default[0].type == "reject" and (.transports.docker | type) == "object"' "$policy" >/dev/null \
    || { echo "sign-policy: $policy does not have the expected Universal Blue shape" >&2; exit 1; }
tmp="$(mktemp)"
jq --arg repo "$repo" --arg key "$key" \
   '.transports.docker[$repo] = [{"type": "sigstoreSigned", "keyPath": $key, "signedIdentity": {"type": "matchRepository"}}]' \
   "$policy" > "$tmp"
install -m 0644 "$tmp" "$policy"
rm -f "$tmp"
jq -e --arg repo "$repo" '.transports.docker[$repo][0].keyPath' "$policy" >/dev/null
echo "sign-policy: $repo must now be signed with $key"
