#!/bin/bash
# ok/bad/soft always succeed, so "cmd && ok || bad" is safe here.
# shellcheck disable=SC2015
# check-upstream.sh: confirm that everything the image build and the AI stack pull
# from the internet still exists (base image, repos, packages, container images, models).
# Needs: bash, curl, node. Read-only; downloads only small metadata.
#
#   tests/check-upstream.sh          # required items only
#   tests/check-upstream.sh --all    # also the optional extras in build.sh

set -uo pipefail

FEDORA=45
pass=0; fail=0; warn=0
ok()   { printf '  PASS  %s\n' "$*"; pass=$((pass + 1)); }
bad()  { printf '  FAIL  %s\n' "$*"; fail=$((fail + 1)); }
soft() { printf '  WARN  %s\n' "$*"; warn=$((warn + 1)); }

json() { node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const o=JSON.parse(s);const f=new Function("o","return ("+process.argv[1]+")");const r=f(o);console.log(typeof r==="string"?r:JSON.stringify(r))}catch(e){process.exit(1)}})' "$1"; }

MANIFEST_ACCEPT='application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json'

# image_exists <registry> <repo> <tag> <token-url>
image_exists() {
    local reg="$1" repo="$2" tag="$3" tokurl="$4" token code
    token="$(curl -fsS "$tokurl" | json 'o.token || o.access_token')" || { echo "no-token"; return 1; }
    code="$(curl -s -o /dev/null -w '%{http_code}' -I -H "Authorization: Bearer $token" -H "Accept: $MANIFEST_ACCEPT" "https://$reg/v2/$repo/manifests/$tag")"
    [ "$code" = "200" ]
}

ghcr()   { image_exists ghcr.io "$1" "$2" "https://ghcr.io/token?scope=repository:$1:pull"; }
dockerhub() { image_exists registry-1.docker.io "$1" "$2" "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$1:pull"; }

fedora_pkg() {  # name -> prints version if found in Fedora $FEDORA (incl. updates)
    curl -fsS "https://mdapi.fedoraproject.org/f$FEDORA/pkg/$1" 2>/dev/null | json 'o.version + "-" + o.release'
}

echo "== Base image =="
if ghcr ublue-os/bazzite-nvidia-open stable; then ok "ghcr.io/ublue-os/bazzite-nvidia-open:stable exists"
else bad "ghcr.io/ublue-os/bazzite-nvidia-open:stable not found"; fi

echo "== Fedora $FEDORA packages (build.sh) =="
for p in jq nvtop; do
    v="$(fedora_pkg "$p")" && ok "$p $v" || bad "$p not found in Fedora $FEDORA"
done

echo "== Docker CE repo for Fedora $FEDORA =="
listing="$(curl -fsS "https://download.docker.com/linux/fedora/$FEDORA/x86_64/stable/Packages/" 2>/dev/null)"
for p in containerd.io docker-buildx-plugin docker-ce docker-ce-cli docker-compose-plugin; do
    if grep -q "href=\"$p-[0-9]" <<<"$listing"; then ok "$p available"; else bad "$p missing for Fedora $FEDORA"; fi
done
curl -fsS -o /dev/null "https://download.docker.com/linux/fedora/docker-ce.repo" && ok "docker-ce.repo file reachable" || bad "docker-ce.repo file unreachable"

echo "== NVIDIA Container Toolkit repo =="
curl -fsS -o /dev/null "https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo" && ok "repo file reachable" || bad "repo file unreachable"
repomd="$(curl -fsS "https://nvidia.github.io/libnvidia-container/stable/rpm/x86_64/repodata/repomd.xml" 2>/dev/null)"
if grep -q primary <<<"$repomd"; then ok "x86_64 repodata present"; else bad "x86_64 repodata missing"; fi

echo "== Container images (AI stack) =="
dockerhub ollama/ollama latest && ok "docker.io/ollama/ollama:latest" || bad "docker.io/ollama/ollama:latest not found"
ghcr remsky/kokoro-fastapi-gpu latest && ok "ghcr.io/remsky/kokoro-fastapi-gpu:latest" || bad "ghcr.io/remsky/kokoro-fastapi-gpu:latest not found (voice profile)"

echo "== Ollama models named in SETUP.md =="
for m in gpt-oss:20b qwen3:14b qwen2.5:7b nomic-embed-text:latest; do
    code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' "https://registry.ollama.ai/v2/library/${m%%:*}/manifests/${m#*:}")"
    [ "$code" = "200" ] && ok "$m" || bad "$m (HTTP $code)"
done

echo "== Odysseus (assistant) =="
found=""
for f in docker-compose.yml compose.yaml compose.yml docker-compose.yaml; do
    body="$(curl -fsS "https://raw.githubusercontent.com/odysseus-dev/odysseus/dev/$f" 2>/dev/null)" && { found="$f"; break; }
done
if [ -n "$found" ]; then
    ok "compose file: $found"
    grep -Eq '^  odysseus:' <<<"$body" && ok "service 'odysseus' defined" || bad "no service named 'odysseus' (update odysseus.override.yaml)"
    grep -q '7011' <<<"$body" && ok "port 7011 referenced" || soft "port 7011 not found in $found"
else
    bad "no compose file found on the dev branch"
fi
curl -fsS -o /dev/null "https://raw.githubusercontent.com/odysseus-dev/odysseus/dev/.env.example" && ok ".env.example present" || bad ".env.example missing (rig-ai odysseus-setup copies it)"

if [ "${1:-}" = "--all" ]; then
    echo "== Optional extras (commented out in build.sh) =="
    for p in hyprland hyprpaper hyprlock waybar rofi; do
        v="$(fedora_pkg "$p")" && ok "$p $v" || soft "$p not in Fedora $FEDORA"
    done
    chroots="$(curl -fsS "https://copr.fedorainfracloud.org/api_3/project/?ownername=codifryed&projectname=CoolerControl" 2>/dev/null | json 'Object.keys(o.chroot_repos||{}).join(" ")')"
    grep -q "fedora-$FEDORA-x86_64" <<<"$chroots" && ok "CoolerControl COPR builds for fedora-$FEDORA" || soft "CoolerControl COPR has no fedora-$FEDORA-x86_64 chroot"
fi

echo
echo "Result: $pass passed, $fail failed, $warn warnings"
[ "$fail" -eq 0 ]
