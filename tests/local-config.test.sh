#!/usr/bin/env bash
# Off-device tests for scripts/local-config.sh, against a local bare repo
# standing in for GitHub (so no deploy key or network). Run by the flake
# check `local-config`, or directly:
#   bash tests/local-config.test.sh [path/to/local-config.sh]
set -euo pipefail

SCRIPT="${1:-$(dirname "$0")/../scripts/local-config.sh}"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git config --global init.defaultBranch main
git config --global user.name test
git config --global user.email test@example.com

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# The "GitHub" repo: main, plus a nick branch with nick's drawers file.
git init -q --bare "$WORK/remote.git"
git clone -q "$WORK/remote.git" "$WORK/seed" 2>/dev/null
(
  cd "$WORK/seed"
  mkdir -p system
  echo '{"base": true}' >system/default_system.json
  git add -A && git commit -qm base && git push -q origin main
  git checkout -qb nick
  mkdir -p locations
  echo '{"drawers": {}}' >locations/nick_drawers.json
  git add -A && git commit -qm nick && git push -q origin nick
)

run() {
  LOCAL_ROOT="$1" REMOTE="$WORK/remote.git" REQUIRE_GROUP="" SHARED=umask \
    HOSTNAME_CMD="echo ${2:-nick}" bash "$SCRIPT" setup "${@:3}"
}

# An existing root whose files match the branch becomes a clean checkout,
# tracking origin/nick, without its files being touched.
root="$WORK/nick-root"
mkdir -p "$root/system" "$root/locations"
echo '{"base": true}' >"$root/system/default_system.json"
echo '{"drawers": {}}' >"$root/locations/nick_drawers.json"
out=$(run "$root")
echo "$out" | grep -q "checked out nick" || fail "no checkout message: $out"
[ "$(git -C "$root" branch --show-current)" = nick ] || fail "branch isn't nick"
[ "$(git -C "$root" rev-parse --abbrev-ref '@{u}')" = origin/nick ] || fail "no upstream"
[ -z "$(git -C "$root" status --porcelain)" ] || fail "matching files show as changed"
# SHARED reaches git init (the rig's default is group; a build sandbox
# can't set the setgid bit that needs, so the tests use umask, which git
# records as no setting at all).
[ -z "$(git -C "$root" config core.sharedRepository || true)" ] || fail "SHARED not passed to git init"

# A second run leaves it alone.
out=$(run "$root")
echo "$out" | grep -q "already a checkout (nick)" || fail "second run: $out"

# A file that differs from the branch survives and shows as modified.
root2="$WORK/edited-root"
mkdir -p "$root2/locations"
echo '{"drawers": {"plate1": {}}}' >"$root2/locations/nick_drawers.json"
run "$root2" >/dev/null
grep -q plate1 "$root2/locations/nick_drawers.json" || fail "edited file overwritten"
git -C "$root2" status --porcelain | grep -q "M locations/nick_drawers.json" || fail "edit not shown"

# A machine with no branch yet starts it from main.
root3="$WORK/new-root"
mkdir -p "$root3"
out=$(run "$root3" marie)
echo "$out" | grep -q "marie isn't in the repo yet" || fail "new branch: $out"
[ "$(git -C "$root3" branch --show-current)" = marie ] || fail "branch isn't marie"

# Without the group, setup refuses before touching anything.
root4="$WORK/nogroup-root"
mkdir -p "$root4"
if LOCAL_ROOT="$root4" REMOTE="$WORK/remote.git" REQUIRE_GROUP=no-such-group \
  HOSTNAME_CMD="echo nick" bash "$SCRIPT" setup 2>"$WORK/err"; then
  fail "setup ran without the group"
fi
grep -q "isn't in the no-such-group group" "$WORK/err" || fail "no group message"
[ ! -d "$root4/.git" ] || fail "made a checkout without the group"

# The deploy-key check: GitHub's `ssh -T` exits 1 even when it accepts the
# key ("successfully authenticated ... no shell access"), which pipefail
# used to read as a refusal. Fake ssh/ssh-keygen, and point the real alias
# URL at the bare repo so the fetch after the check works offline.
mkdir -p "$WORK/bin"
# Real shebang: the Nix build sandbox has no /usr/bin/env.
bash_path=$(command -v bash)
{ echo "#!$bash_path"; cat <<'FAKE'
echo "Hi Tricca-Technologies-Inc/tricca-autopipette-local-config! You've successfully authenticated, but GitHub does not provide shell access." >&2
exit 1
FAKE
} >"$WORK/bin/ssh"
{ echo "#!$bash_path"; cat <<'FAKE'
while [ $# -gt 0 ]; do [ "$1" = -f ] && { touch "$2" "$2.pub"; }; shift; done
FAKE
} >"$WORK/bin/ssh-keygen"
chmod +x "$WORK/bin/ssh" "$WORK/bin/ssh-keygen"
git config --global url."$WORK/remote.git".insteadOf \
  git@github-local-config:Tricca-Technologies-Inc/tricca-autopipette-local-config.git
root5="$WORK/key-root"
mkdir -p "$root5"
out=$(PATH="$WORK/bin:$PATH" LOCAL_ROOT="$root5" SSH_DIR="$WORK/ssh" REQUIRE_GROUP="" \
  SHARED=umask HOSTNAME_CMD="echo nick" bash "$SCRIPT" setup 2>&1) || fail "accepted key refused: $out"
echo "$out" | grep -q "checked out nick" || fail "no checkout after the key check: $out"
grep -q "^Host github-local-config$" "$WORK/ssh/config" || fail "no ssh host entry"

echo "local-config: all tests passed"
