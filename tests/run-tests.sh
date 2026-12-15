#!/bin/bash
# pass/fail always succeed, so "test && pass || fail" is safe; sed indenting is clearer here.
# shellcheck disable=SC2015,SC2001
# run-tests.sh: rig-os test suite in a synthetic environment.
#
# Static checks (syntax, shellcheck, YAML/Compose schema, desktop entry, image wiring),
# then behaviour tests that run the real rig-ai / rig-game / rig-setup / rig-ai-sleep
# scripts against a mock docker CLI, a mock Ollama HTTP server and mock system tools.
# Needs: bash, curl, jq, node + npm. shellcheck is used when installed.
#
#   tests/run-tests.sh

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BIN="$ROOT/system_files/usr/bin"
SLEEP_HOOK="$ROOT/system_files/usr/lib/systemd/system-sleep/rig-ai-sleep"
SCRIPTS=("$ROOT/build_files/build.sh" "$ROOT/build_files/sign-policy.sh" "$BIN/rig-ai" "$BIN/rig-game" "$BIN/rig-setup" "$SLEEP_HOOK" "$HERE/check-upstream.sh" "$HERE/run-tests.sh" "$HERE/mock/bin/docker")

P=0; F=0
pass() { printf '  PASS  %s\n' "$*"; P=$((P + 1)); }
fail() { printf '  FAIL  %s\n' "$*"; F=$((F + 1)); }
section() { printf '\n== %s ==\n' "$*"; }
expect_has() {  # <label> <text> <needle>
    if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1"; printf '        wanted: %s\n        got:    %s\n' "$3" "$(head -c 500 <<<"$2" | tr '\n' '|')"; fi
}
expect_not() {  # <label> <text> <needle>
    if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1 (unexpected: $3)"; fi
}
expect_rc() {  # <label> <expected> <actual>
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (exit $3, wanted $2)"; fi
}

case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        # Windows jq writes CRLF line endings; a shim with --binary makes it behave like Linux jq.
        JQ_REAL="$(command -v jq)"; JQ_SHIM="$(mktemp -d)"
        printf '#!/bin/bash\nexec "%s" -b "$@"\n' "$JQ_REAL" > "$JQ_SHIM/jq"; chmod +x "$JQ_SHIM/jq"
        export PATH="$JQ_SHIM:$PATH" ;;
esac

for tool in curl jq node npm; do
    command -v "$tool" >/dev/null 2>&1 || { echo "missing required tool: $tool" >&2; exit 2; }
done

# ======================================================================
section "Shell syntax"
for s in "${SCRIPTS[@]}"; do
    if bash -n "$s" 2>/dev/null; then pass "bash -n ${s#"$ROOT"/}"; else fail "bash -n ${s#"$ROOT"/}"; fi
done

section "ShellCheck"
SC="${SHELLCHECK:-$(command -v shellcheck || true)}"
if [ -n "$SC" ]; then
    for s in "${SCRIPTS[@]}"; do
        if out="$("$SC" -x -S style "$s" 2>&1)"; then pass "shellcheck ${s#"$ROOT"/}"; else fail "shellcheck ${s#"$ROOT"/}"; echo "$out" | sed 's/^/        /' | head -20; fi
    done
else
    echo "  SKIP  shellcheck not installed"
fi

section "Executable bits in git"
if git -C "$ROOT" rev-parse >/dev/null 2>&1; then
    # Windows checkouts do not record the executable bit, so a script added there
    # arrives on Linux as 100644 unless git is told. Every shipped script and every
    # mock must be 100755 in the index.
    exes=(build_files/build.sh build_files/sign-policy.sh system_files/usr/bin/rig-ai system_files/usr/bin/rig-game system_files/usr/bin/rig-setup system_files/usr/lib/systemd/system-sleep/rig-ai-sleep)
    for m in "$ROOT"/tests/mock/bin/*; do exes+=("tests/mock/bin/$(basename "$m")"); done
    for s in "${exes[@]}"; do
        mode="$(git -C "$ROOT" ls-files -s -- "$s" | awk '{print $1}')"
        if [ "$mode" = "100755" ]; then pass "$s is 100755"; else fail "$s mode is '${mode:-untracked}' (git update-index --chmod=+x $s)"; fi
    done
else
    echo "  SKIP  not a git checkout"
fi

section "Line endings"
CR=$'\r'   # set outside "$(...)": some bash versions read $'...' literally in there
crlf="$(grep -rlI "$CR" "$ROOT/build_files" "$ROOT/system_files" "$ROOT/Containerfile" "$ROOT/tests" --exclude-dir=node_modules --exclude-dir=.cache 2>/dev/null || true)"
if [ -z "$crlf" ]; then pass "no CRLF in files that go into the image or tests"; else fail "CRLF found in: $crlf"; fi

# ======================================================================
section "Static validation (YAML, Compose schema, desktop entry, image wiring)"
[ -d "$HERE/node_modules" ] || (cd "$HERE" && npm ci --silent --no-audit --no-fund >/dev/null 2>&1) || echo "  WARN  npm ci failed"
mkdir -p "$HERE/.cache"
[ -s "$HERE/.cache/compose-spec.json" ] || curl -fsSL -o "$HERE/.cache/compose-spec.json" https://raw.githubusercontent.com/compose-spec/compose-spec/main/schema/compose-spec.json 2>/dev/null || rm -f "$HERE/.cache/compose-spec.json"
[ -s "$HERE/.cache/odysseus-compose.yml" ] || curl -fsSL -o "$HERE/.cache/odysseus-compose.yml" https://raw.githubusercontent.com/odysseus-dev/odysseus/dev/docker-compose.yml 2>/dev/null || rm -f "$HERE/.cache/odysseus-compose.yml"
if out="$(node "$HERE/lib/validate.js" 2>&1)"; then rc=0; else rc=$?; fi
echo "$out" | grep -v '^validate.js:' | sed 's/^/  /'
P=$((P + $(grep -c '  PASS  ' <<<"$out"))); F=$((F + $(grep -c '  FAIL  ' <<<"$out")))
[ "$rc" -eq 0 ] || [ "$(grep -c '  FAIL  ' <<<"$out")" -gt 0 ] || fail "validate.js crashed: $(tail -3 <<<"$out")"

section "Image signature policy (build_files/sign-policy.sh)"
pol="$(mktemp)"; cat > "$pol" <<'JSON'
{"default":[{"type":"reject"}],"transports":{"docker":{"":[{"type":"insecureAcceptAnything"}],"ghcr.io/ublue-os":[{"type":"sigstoreSigned","keyPaths":["/etc/pki/containers/ublue-os.pub"],"signedIdentity":{"type":"matchRepository"}}]},"docker-daemon":{"":[{"type":"insecureAcceptAnything"}]}}}
JSON
if bash "$ROOT/build_files/sign-policy.sh" "$pol" "$ROOT/cosign.pub" ghcr.io/yemiw67/rig-os >/dev/null; then pass "policy script succeeds on a Universal Blue shaped policy"; else fail "policy script failed"; fi
expect_has "rig-os entry added" "$(jq -c '.transports.docker["ghcr.io/yemiw67/rig-os"]' "$pol")" '"type":"sigstoreSigned"'
expect_has "rig-os entry matches the repository" "$(jq -c '.transports.docker["ghcr.io/yemiw67/rig-os"][0].signedIdentity' "$pol")" '{"type":"matchRepository"}'
expect_has "Universal Blue entry kept" "$(jq -c '.transports.docker["ghcr.io/ublue-os"][0].type' "$pol")" '"sigstoreSigned"'
expect_has "default still rejects" "$(jq -c .default "$pol")" '[{"type":"reject"}]'
bash "$ROOT/build_files/sign-policy.sh" "$pol" "$ROOT/cosign.pub" ghcr.io/yemiw67/rig-os >/dev/null
expect_has "running it twice leaves one entry" "$(jq '.transports.docker["ghcr.io/yemiw67/rig-os"] | length' "$pol")" "1"
echo '{"default":[{"type":"insecureAcceptAnything"}],"transports":{}}' > "$pol"
if bash "$ROOT/build_files/sign-policy.sh" "$pol" "$ROOT/cosign.pub" ghcr.io/yemiw67/rig-os >/dev/null 2>&1; then fail "policy script accepted an unexpected base policy"; else pass "policy script refuses an unexpected base policy (build would fail loudly)"; fi
if bash "$ROOT/build_files/sign-policy.sh" "$pol" "$ROOT/does-not-exist.pub" ghcr.io/yemiw67/rig-os >/dev/null 2>&1; then fail "policy script accepted a missing key"; else pass "policy script refuses a missing key"; fi
rm -f "$pol"

# ======================================================================
# Synthetic environment
MOCK_STATE="$(mktemp -d)"
export MOCK_STATE MOCK_LIB="$HERE/lib"
SLEEP_DIR="$(dirname "$SLEEP_HOOK")"
export PATH="$HERE/mock/bin:$BIN:$SLEEP_DIR:$PATH"
export RIG_COMPOSE_FILE="$ROOT/system_files/usr/share/rig-os/ai/compose.yaml"
export RIG_OVERRIDE_FILE="$ROOT/system_files/usr/share/rig-os/ai/odysseus.override.yaml"
export XDG_RUNTIME_DIR="$MOCK_STATE/run" XDG_CONFIG_HOME="$MOCK_STATE/config" HOME="$MOCK_STATE/home"
export RIG_OPEN_WAIT=3 RIG_QUIET=0 RIG_ODYSSEUS_REF=0123abcd0123abcd0123abcd0123abcd0123abcd
mkdir -p "$XDG_RUNTIME_DIR" "$HOME"
unset MOCK_UID SUDO_USER

node "$HERE/mock/ollama-server.js" "$MOCK_STATE/port" &
SERVER_PID=$!
cleanup() { kill "$SERVER_PID" 2>/dev/null; rm -rf "$MOCK_STATE"; }
trap cleanup EXIT
for _ in $(seq 1 50); do [ -s "$MOCK_STATE/port" ] && break; sleep 0.1; done
[ -s "$MOCK_STATE/port" ] || { echo "mock Ollama server did not start" >&2; exit 2; }
MOCK_OLLAMA_URL="http://127.0.0.1:$(cat "$MOCK_STATE/port")"
export MOCK_OLLAMA_URL
export OLLAMA_URL="$MOCK_OLLAMA_URL" RIG_ASSISTANT_URL="$MOCK_OLLAMA_URL/assistant"

state() { curl -fsS "$MOCK_OLLAMA_URL/__control/state"; }
running() { docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null || echo absent; }
chat() { curl -fsS -o /dev/null "$OLLAMA_URL/api/generate" -d "{\"model\":\"$1\",\"prompt\":\"hi\"}"; }

# ======================================================================
section "rig-ai: help and errors"
out="$(rig-ai --help)"; expect_has "help lists commands" "$out" "Usage: rig-ai"
out="$(rig-ai bogus 2>&1)"; rc=$?; expect_rc "unknown command exits 1" 1 "$rc"; expect_has "unknown command is named" "$out" "Unknown command: bogus"
touch "$MOCK_STATE/docker-denied"
out="$(rig-ai status 2>&1)"; rc=$?
expect_rc "docker unreachable exits 1" 1 "$rc"; expect_has "docker unreachable points to rig-setup" "$out" "Run 'rig-setup'"
rm -f "$MOCK_STATE/docker-denied"
out="$(rig-ai pull gpt-oss:20b 2>&1)"; rc=$?
expect_rc "pull before up fails" 1 "$rc"; expect_has "pull before up explains" "$out" "Ollama isn't running"

section "rig-ai: private state folder"
uid=$((70000 + RANDOM)); sdir="/tmp/rig-ai-$uid"; rm -rf "$sdir"
out="$(env -u XDG_RUNTIME_DIR MOCK_UID=$uid rig-ai status 2>&1)"; rc=$?
expect_rc "works without XDG_RUNTIME_DIR" 0 "$rc"
[ -d "$sdir" ] && [ -O "$sdir" ] && pass "creates its own private folder in /tmp" || fail "no private state folder"
rm -rf "$sdir"
if [ "$(uname -s)" = Linux ]; then
    mkdir -p "$MOCK_STATE/elsewhere"; ln -s "$MOCK_STATE/elsewhere" "$sdir"
    out="$(env -u XDG_RUNTIME_DIR MOCK_UID=$uid rig-ai status 2>&1)"; rc=$?
    expect_rc "refuses a planted symlink" 1 "$rc"; expect_has "explains the refusal" "$out" "refusing to use it"
    rm -f "$sdir"
else
    echo "  SKIP  symlink test (Linux only)"
fi

section "rig-ai: start, models, status"
out="$(rig-ai status)"; expect_has "status before first start" "$out" "not started"
out="$(rig-ai up 2>&1)"; rc=$?
expect_rc "up succeeds" 0 "$rc"; expect_has "up reports start" "$out" "Local AI started"
[ -e "$MOCK_STATE/networks/rig-ai" ] && pass "up created the shared rig-ai network" || fail "rig-ai network missing"
expect_has "ollama container running" "$(running ollama)" "true"
expect_has "kokoro not started without --voice" "$(running kokoro)" "absent"
rig-ai pull gpt-oss:20b >/dev/null && rig-ai pull qwen2.5:7b >/dev/null
out="$(rig-ai models)"; expect_has "models lists gpt-oss:20b" "$out" "gpt-oss:20b"; expect_has "models lists qwen2.5:7b" "$out" "qwen2.5:7b"
out="$(rig-ai status)"; expect_has "status: running" "$out" "Local AI    running"; expect_has "status: nothing loaded" "$out" "none loaded"
chat gpt-oss:20b
out="$(rig-ai status)"
expect_has "status shows loaded model and VRAM" "$out" "gpt-oss:20b, 13.9 GB in VRAM"
expect_has "status shows GPU memory" "$out" "NVIDIA GeForce RTX 5080, 14.5 of 15.9 GB used"
expect_has "status: assistant not installed" "$out" "not installed ('rig-ai odysseus-setup')"
echo "        --- sample 'rig-ai status' ---"; sed 's/^/        /' <<<"$out"

section "rig-ai: unload, pause, resume"
out="$(rig-ai unload)"; expect_has "unload names the model" "$out" "Unloaded gpt-oss:20b"
expect_has "VRAM is free after unload" "$(state)" '"loaded":[]'
out="$(rig-ai unload)"; expect_has "unload with nothing loaded" "$out" "No model was loaded."
chat qwen2.5:7b
out="$(rig-ai pause)"; expect_has "pause reports" "$out" "Local AI paused; the GPU is free."
expect_has "ollama stopped" "$(running ollama)" "false"
out="$(rig-ai status)"; expect_has "status: paused" "$out" "paused; 'rig-ai resume' to restart"
out="$(rig-ai resume)"; expect_has "resume reports" "$out" "Local AI resumed."
expect_has "ollama running again" "$(running ollama)" "true"
out="$(rig-ai resume)"; expect_has "second resume is a no-op" "$out" "Not paused"
out="$(rig-ai up --voice 2>&1)"; expect_has "kokoro started with --voice" "$(running kokoro)" "true"
rig-ai pause >/dev/null
expect_has "pause stops kokoro too" "$(running kokoro)" "false"
rig-ai resume >/dev/null
expect_has "resume restarts kokoro" "$(running kokoro)" "true"
expect_has "resume restarts ollama" "$(running ollama)" "true"

section "rig-game: GPU hand-off"
chat gpt-oss:20b
# shellcheck disable=SC2016  # single quotes on purpose: the inner bash expands these
rig-game bash -c 'docker inspect -f "{{.State.Running}}" ollama > "$MOCK_STATE/during"; curl -fsS "$MOCK_OLLAMA_URL/__control/state" > "$MOCK_STATE/during-state"; exit 7'
rc=$?
expect_rc "game exit code passes through" 7 "$rc"
expect_has "AI stopped while the game ran" "$(cat "$MOCK_STATE/during")" "false"
expect_has "no model in VRAM while the game ran" "$(cat "$MOCK_STATE/during-state")" '"loaded":[]'
expect_has "AI back after the game" "$(running ollama)" "true"
expect_has "voice back after the game" "$(running kokoro)" "true"
[ ! -e "$XDG_RUNTIME_DIR/rig-ai.games" ] && pass "game counter cleared" || fail "game counter left behind"

# shellcheck disable=SC2016  # single quotes on purpose: the inner bash expands these
rig-game bash -c '
  rig-game bash -c "exit 0"
  docker inspect -f "{{.State.Running}}" ollama > "$MOCK_STATE/nested-after-inner"
  rig-ai status > "$MOCK_STATE/nested-status"'
expect_has "nested games: AI stays paused until the last game exits" "$(cat "$MOCK_STATE/nested-after-inner")" "false"
expect_has "status explains the game pause" "$(cat "$MOCK_STATE/nested-status")" "paused while 1 game(s) run"
expect_has "nested games: AI back after the last game" "$(running ollama)" "true"

rig-ai pause >/dev/null
rig-game bash -c 'exit 0'
expect_has "a stack you paused yourself stays paused after a game" "$(running ollama)" "false"
rig-ai resume >/dev/null

rig-ai down >/dev/null 2>&1
rig-game bash -c 'exit 0'
expect_has "a stopped stack is not started by a game" "$(running ollama)" "absent"
out="$(rig-game 2>&1)"; rc=$?; expect_rc "rig-game without a command exits 2" 2 "$rc"

if command -v setsid >/dev/null 2>&1; then
    rig-ai up >/dev/null 2>&1
    setsid rig-game sleep 30 &
    gpid=$!
    for _ in $(seq 1 30); do [ "$(running ollama)" = false ] && break; sleep 0.2; done
    kill -TERM -- "-$gpid" 2>/dev/null; wait "$gpid" 2>/dev/null
    for _ in $(seq 1 30); do [ "$(running ollama)" = true ] && break; sleep 0.2; done
    expect_has "AI resumes when Steam kills the game" "$(running ollama)" "true"
else
    echo "  SKIP  kill test (no setsid)"
fi

section "rig-ai: notifications (menu entries)"
rig-ai up >/dev/null 2>&1
out="$(rig-ai --notify pause)"
expect_has "--notify prints nothing to the terminal" "[$out]" "[]"
expect_has "--notify sends the result" "$(cat "$MOCK_STATE/notifications" 2>/dev/null)" "Local AI paused; the GPU is free."
: > "$MOCK_STATE/notifications"
out="$(rig-ai --notify up)"
expect_has "--notify up is a one-line summary (no compose noise)" "$(cat "$MOCK_STATE/notifications")" "Local AI started"
expect_not "--notify up hides compose progress" "$(cat "$MOCK_STATE/notifications")" "Container"
touch "$MOCK_STATE/docker-denied"; : > "$MOCK_STATE/notifications"
rig-ai --notify status; rc=$?
expect_rc "--notify keeps the failure exit code" 1 "$rc"
expect_has "failures are critical notifications" "$(cat "$MOCK_STATE/notifications")" "-u critical"
rm -f "$MOCK_STATE/docker-denied"

section "Assistant (Odysseus)"
out="$(rig-ai open 2>&1)"; rc=$?
expect_rc "open before setup fails" 1 "$rc"; expect_has "open before setup explains" "$out" "isn't installed yet"
out="$(rig-ai odysseus-setup 2>&1)"; rc=$?
expect_rc "odysseus-setup succeeds" 0 "$rc"
[ -f "$HOME/odysseus/docker-compose.override.yml" ] && pass "override installed as docker-compose.override.yml" || fail "override not installed"
[ -f "$HOME/odysseus/.env" ] && pass ".env created from .env.example" || fail ".env missing"
expect_has "install dir remembered" "$(cat "$XDG_CONFIG_HOME/rig-ai/config")" "ODYSSEUS_DIR=$HOME/odysseus"
cmp -s "$RIG_OVERRIDE_FILE" "$HOME/odysseus/docker-compose.override.yml" && pass "override content is the shipped file" || fail "override content differs"
rig-ai down >/dev/null 2>&1
rig-ai open; rc=$?
expect_rc "open succeeds" 0 "$rc"
sleep 0.3
expect_has "open started Ollama" "$(running ollama)" "true"
expect_has "open started the assistant" "$(running odysseus-odysseus-1)" "true"
expect_has "open launched the browser" "$(cat "$MOCK_STATE/opened" 2>/dev/null)" "$RIG_ASSISTANT_URL"
out="$(rig-ai status)"; expect_has "status: assistant running" "$out" "running at $RIG_ASSISTANT_URL"
echo 1 > "$XDG_RUNTIME_DIR/rig-ai.games"
out="$(rig-ai open 2>&1)"; rc=$?
expect_rc "open refuses while a game runs" 1 "$rc"; expect_has "open explains the game pause" "$out" "A game is running"
rm -f "$XDG_RUNTIME_DIR/rig-ai.games"
MOCK_ODYSSEUS_COMPOSE_NAME=compose.yaml rig-ai odysseus-setup "$MOCK_STATE/ody2" >/dev/null 2>&1
[ -f "$MOCK_STATE/ody2/compose.override.yaml" ] && pass "override follows compose.yaml naming" || fail "override name wrong for compose.yaml"
for v in APP_BIND CHROMADB_BIND NTFY_BIND; do
    expect_has "setup pins $v to this PC" "$(cat "$HOME/odysseus/.env")" "$v=127.0.0.1"
done
expect_has "setup pins the Odysseus checkout to the reviewed commit" "$(cat "$MOCK_STATE/calls.log")" "checkout --quiet --detach 0123abcd0123abcd"
expect_has "setup pins the Odysseus image by digest" "$(cat "$HOME/odysseus/.env")" "ODYSSEUS_IMAGE=ghcr.io/odysseus-dev/odysseus:1.0.3@sha256:"
out="$(rig-ai odysseus-setup 2>&1)"
expect_has "setup names the pinned version" "$out" "Pinned version:              ghcr.io/odysseus-dev/odysseus:1.0.3"
expect_not "re-run on a pinned checkout is quiet" "$out" "recommends"
mkdir -p "$MOCK_STATE/ody4/.git"; echo feedfacefeedface > "$MOCK_STATE/ody4/.git/HEAD-mock"; cp "$HOME/odysseus/.env.example" "$MOCK_STATE/ody4/"
out="$(rig-ai odysseus-setup "$MOCK_STATE/ody4" 2>&1)"; expect_has "re-run on another commit says what rig-os recommends" "$out" "recommends 0123abcd0123"
touch "$MOCK_STATE/git-checkout-fail"; out="$(rig-ai odysseus-setup "$MOCK_STATE/ody5" 2>&1)"; rc=$?; rm -f "$MOCK_STATE/git-checkout-fail"
expect_rc "setup still succeeds when the pin cannot be applied" 0 "$rc"; expect_has "and warns about it" "$out" "could not pin Odysseus"
mkdir -p "$MOCK_STATE/ody3/.git"; printf 'LLM_HOST=localhost\nAPP_BIND=0.0.0.0' > "$MOCK_STATE/ody3/.env"
out="$(rig-ai odysseus-setup "$MOCK_STATE/ody3" 2>&1)"
expect_has "setup warns about a LAN-wide bind" "$out" "Warning: APP_BIND=0.0.0.0"
expect_has "setup keeps your own APP_BIND" "$(cat "$MOCK_STATE/ody3/.env")" "APP_BIND=0.0.0.0"
expect_has "setup appends on a new line (no trailing newline in .env)" "$(sed -n 3p "$MOCK_STATE/ody3/.env")" "ODYSSEUS_IMAGE=ghcr.io/odysseus-dev/odysseus:1.0.3"
expect_has "setup adds the missing binds" "$(sed -n 4p "$MOCK_STATE/ody3/.env")" "CHROMADB_BIND=127.0.0.1"

section "Desktop menu entries (run each Exec line)"
desktop="$ROOT/system_files/usr/share/applications/rig-ai.desktop"
while IFS= read -r exec; do
    : > "$MOCK_STATE/notifications"
    # shellcheck disable=SC2086
    if $exec >/dev/null 2>&1; then pass "menu: $exec"; else fail "menu: $exec (exit $?)"; fi
done < <(sed -n 's/^Exec=//p' "$desktop")

section "Suspend/resume hook"
rig-ai up --voice >/dev/null 2>&1; chat gpt-oss:20b
: > "$MOCK_STATE/calls.log"
export RIG_RUN_DIR="$MOCK_STATE/runroot" RIG_RUN_USER_DIR="$MOCK_STATE/run-user" RIG_RESUME_DELAY=0
mkdir -p "$RIG_RUN_DIR" "$RIG_RUN_USER_DIR/1000/podman"; : > "$RIG_RUN_USER_DIR/1000/podman/podman.sock"
rig-ai-sleep pre suspend
expect_has "pre: containers handled as their owner, not root" "$(cat "$MOCK_STATE/calls.log")" "runuser -u gamer -- env XDG_RUNTIME_DIR=$RIG_RUN_USER_DIR/1000"
expect_has "pre: ollama stopped" "$(running ollama)" "false"
expect_has "pre: kokoro stopped" "$(running kokoro)" "false"
rig-ai-sleep post suspend
expect_has "post: nvidia_uvm unloaded" "$(cat "$MOCK_STATE/calls.log")" "modprobe -r nvidia_uvm"
expect_has "post: nvidia_uvm reloaded" "$(cat "$MOCK_STATE/calls.log")" "modprobe nvidia_uvm"
for _ in $(seq 1 30); do [ "$(running ollama)" = true ] && [ "$(running kokoro)" = true ] && break; sleep 0.2; done
expect_has "post: ollama restarted" "$(running ollama)" "true"
expect_has "post: kokoro restarted" "$(running kokoro)" "true"
expect_has "post: restart runs from a timer in the user's systemd, not the hook" "$(cat "$MOCK_STATE/calls.log")" "systemd-run --user --quiet --no-block --on-active=0"
rig-ai down >/dev/null 2>&1; : > "$MOCK_STATE/calls.log"
rig-ai-sleep pre suspend; rig-ai-sleep post suspend; sleep 0.3
expect_not "nothing running: no containers started after resume" "$(cat "$MOCK_STATE/calls.log")" "podman start"
rm -f "$RIG_RUN_USER_DIR/1000/podman/podman.sock"; rig-ai up >/dev/null 2>&1; : > "$MOCK_STATE/calls.log"
rig-ai-sleep pre suspend
expect_not "no user container service: the hook leaves containers alone" "$(cat "$MOCK_STATE/calls.log")" "podman stop"
: > "$RIG_RUN_USER_DIR/1000/podman/podman.sock"

section "rig-setup"
: > "$MOCK_STATE/calls.log"
MOCK_UID=1000 rig-setup >/dev/null 2>&1; rc=$?
expect_rc "non-root run hands over to sudo" 1 "$rc"; expect_has "sudo was used" "$(cat "$MOCK_STATE/calls.log")" "sudo"
out="$(MOCK_UID=0 rig-setup 2>&1)"; rc=$?
expect_rc "plain root run is refused" 1 "$rc"; expect_has "root run explains" "$out" "normal user"
out="$(MOCK_UID=0 SUDO_USER=gamer rig-setup 2>&1)"; rc=$?
expect_rc "setup completes" 0 "$rc"
expect_has "lingering enabled for the user" "$(cat "$MOCK_STATE/calls.log")" "loginctl enable-linger gamer"
expect_has "user container service started" "$(cat "$MOCK_STATE/calls.log")" "systemctl --user -M gamer@ start podman.socket podman-restart.service"
expect_has "reports the container service" "$out" "[ok]   container service is running for gamer"
expect_has "reports podman" "$out" "[ok]   podman version 6.2.1"
expect_has "reports the docker CLI" "$out" "[ok]   docker CLI and compose plugin present"
expect_has "reports the GPU CDI device" "$out" "[ok]   GPU visible to containers (CDI device nvidia.com/gpu=all)"
expect_not "no docker group anywhere" "$out" "docker group"
expect_not "no root daemon started" "$(cat "$MOCK_STATE/calls.log")" "docker.service"
expect_has "reports Secure Boot" "$out" "[ok]   Secure Boot is on"
expect_has "reports NVIDIA driver" "$out" "NVIDIA GeForce RTX 5080, 620.85.02"
expect_has "mentions next steps" "$out" "rig-ai odysseus-setup"
if [ -e /dev/ntsync ]; then expect_has "all checks pass" "$out" "All checks passed."; else skip "all checks pass (no /dev/ntsync on this machine)"; fi
touch "$MOCK_STATE/sb-off" "$MOCK_STATE/no-gpu" "$MOCK_STATE/no-cdi" "$MOCK_STATE/systemctl-fail"
out="$(MOCK_UID=0 SUDO_USER=gamer rig-setup 2>&1)"
expect_has "warns when Secure Boot is off" "$out" "[warn] Secure Boot is OFF"
expect_has "warns when the NVIDIA driver is missing" "$out" "ujust enroll-secure-boot-key"
expect_has "warns when the GPU has no CDI spec" "$out" "nvidia-cdi-refresh.service"
expect_has "warns when the user service is not up yet" "$out" "log out and back in"
n=4; [ -e /dev/ntsync ] || n=5   # ntsync is missing on the test machine itself
expect_has "counts problems" "$out" "$n check(s) need attention"
rm -f "$MOCK_STATE/sb-off" "$MOCK_STATE/no-gpu" "$MOCK_STATE/no-cdi" "$MOCK_STATE/systemctl-fail"

# ======================================================================
printf '\nResult: %d passed, %d failed\n' "$P" "$F"
[ "$F" -eq 0 ]
