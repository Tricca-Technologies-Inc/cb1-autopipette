#!/usr/bin/env bash
# Off-device tests for scripts/tricca-switch.sh (issue #106), with fake store
# paths, a fake profile, and fake systemctl/git on PATH. Run by the flake
# check `tricca-switch`, or directly:
#   bash tests/tricca-switch.test.sh [path/to/tricca-switch.sh]
set -euo pipefail

SCRIPT="${1:-$(dirname "$0")/../scripts/tricca-switch.sh}"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# A fake system-manager store path: bin/register-profile points the fake
# profile at it, bin/activate records itself. Either fails if the matching
# marker file exists ($WORK/fail-register-<name>, $WORK/fail-activate-<name>).
mkpath() {
  local p="$WORK/store/$1"
  mkdir -p "$p/bin"
  cat >"$p/bin/register-profile" <<EOF
#!$BASH
echo "register $1" >>"$WORK/actions"
[ ! -e "$WORK/fail-register-$1" ] || exit 1
ln -sfn "$p" "$WORK/profile"
EOF
  cat >"$p/bin/activate" <<EOF
#!$BASH
echo "activate $1" >>"$WORK/actions"
[ ! -e "$WORK/fail-activate-$1" ] || exit 1
EOF
  chmod +x "$p/bin/"*
}

mkdir -p "$WORK/bin" "$WORK/state"
cat >"$WORK/bin/systemctl" <<EOF
#!$BASH
echo "systemctl \$*" >>"$WORK/actions"
EOF
cat >"$WORK/bin/git" <<EOF
#!$BASH
cat "$WORK/head"
EOF
cat >"$WORK/ok" <<EOF
#!$BASH
echo "\$(basename "\$0") \$*" >>"$WORK/actions"
EOF
cat >"$WORK/unhealthy" <<EOF
#!$BASH
echo "health FAIL" >>"$WORK/actions"
exit 1
EOF
chmod +x "$WORK/bin/"* "$WORK/ok" "$WORK/unhealthy"

reset() {
  rm -rf "$WORK/store" "$WORK/fail-"* "$WORK/profile"
  : >"$WORK/actions"
  mkpath old
  mkpath new
  ln -sfn "$WORK/store/old" "$WORK/profile"
  echo abc123 >"$WORK/head"
  printf 'path=%s\ncommit=%s\n' "$WORK/store/new" abc123 >"$WORK/state/primed"
  HEALTH="$WORK/ok"
}

run() { # sets $rc and $out
  rc=0
  out=$(PATH="$WORK/bin:$PATH" \
    TRICCA_SWITCH_PROFILE="$WORK/profile" \
    TRICCA_SWITCH_STATE="$WORK/state" \
    TRICCA_SWITCH_REPO="$WORK/repo" \
    TRICCA_SWITCH_IO_TUNING="$WORK/ok" \
    TRICCA_SWITCH_SAMPLER="$WORK/ok" \
    TRICCA_SWITCH_HEALTH="$HEALTH" \
    TRICCA_SWITCH_SAMPLER_GRACE=0 \
    bash "$SCRIPT" "$WORK/state/switch.log" "$@" 2>&1) || rc=$?
}
acted() { grep -qxF -- "$1" "$WORK/actions" || fail "no action '$1'; actions:"$'\n'"$(cat "$WORK/actions")"$'\n'"output:"$'\n'"$out"; }
not_acted() { ! grep -qF -- "$1" "$WORK/actions" || fail "unexpected action '$1'; actions:"$'\n'"$(cat "$WORK/actions")"; }
profile_is() { [ "$(readlink "$WORK/profile")" = "$WORK/store/$1" ] || fail "profile is $(readlink "$WORK/profile"), wanted $1"; }
result_is() { grep -qx "RESULT: $1" "$WORK/state/switch.log" || fail "log lacks 'RESULT: $1':"$'\n'"$(cat "$WORK/state/switch.log")"; }

# Primed path, repo on the commit it was built from: register + activate it,
# with the services stopped around it and the health check after.
reset
run
[ "$rc" -eq 0 ] || fail "clean switch exited $rc: $out"
acted "systemctl stop kiosk autopipette"
acted "register new"
acted "activate new"
acted "systemctl start autopipette kiosk"
profile_is new
result_is ok
[ "$(head -1 "$WORK/actions")" = "systemctl stop kiosk autopipette" ] || fail "services not stopped first"

# Repo moved on since priming: refuse, touch nothing.
reset
echo def456 >"$WORK/head"
run
[ "$rc" -eq 1 ] || fail "commit mismatch exited $rc"
grep -q "re-prime" <<<"$out" || fail "mismatch doesn't say to re-prime: $out"
not_acted systemctl
not_acted register
profile_is old

# Primed path missing from the store: refuse, touch nothing.
reset
rm -rf "$WORK/store/new"
run
[ "$rc" -eq 1 ] || fail "missing path exited $rc"
not_acted systemctl
profile_is old

# Nothing primed and no argument: refuse.
reset
rm "$WORK/state/primed"
run
[ "$rc" -eq 1 ] || fail "nothing primed exited $rc"
not_acted systemctl

# An explicit store path overrides the primed file (no commit check).
reset
mkpath other
echo def456 >"$WORK/head"
run "$WORK/store/other"
[ "$rc" -eq 0 ] || fail "explicit path exited $rc: $out"
acted "activate other"
profile_is other

# Activate fails: roll back to the previous generation, still restart the
# services, exit 2.
reset
touch "$WORK/fail-activate-new"
run
[ "$rc" -eq 2 ] || fail "failed activate exited $rc: $out"
acted "register old"
acted "activate old"
acted "systemctl start autopipette kiosk"
profile_is old
result_is rolled-back
grep -q "rolled back" <<<"$out" || fail "rollback not reported: $out"

# Register fails: nothing activated, services restarted, exit 1.
reset
touch "$WORK/fail-register-new"
run
[ "$rc" -eq 1 ] || fail "failed register exited $rc"
not_acted "activate"
acted "systemctl start autopipette kiosk"
profile_is old
result_is failed

# Activation fine, health check fails: report it, no rollback, exit 3.
reset
HEALTH="$WORK/unhealthy"
run
[ "$rc" -eq 3 ] || fail "unhealthy exited $rc"
not_acted "register old"
profile_is new
result_is unhealthy

echo "tricca-switch: all tests passed"
