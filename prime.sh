#!/usr/bin/env bash
# Run from a WORKSTATION checkout of this repo (not on a CB1). Builds
# systemConfigs.default locally and pushes the closure straight into a
# machine's Nix store over SSH -- so the `switch` that follows finds the
# build already present and skips fetching/building it from the internet.
# For when a machine only has wifi/hotspot internet too slow or unreliable
# for `switch` to build on-device directly. See ADR-0009 and README's
# "Updating machines" section.
#
# Requires: workstation and the target machine joined to the same local
# network (wifi or hotspot -- doesn't need to be ethernet, does need to be
# the same network, not routed over the internet).
#
# Unattended runs (issue #121): the machine's password (SSH login without a
# key, and sudo) is asked once, up front, or taken from PRIME_PASS in the
# environment -- never from the command line, where `ps` and shell history
# would show it. A machine that's behind this checkout is fast-forwarded to
# it over the same SSH link (a git bundle; no GitHub access needed there).
set -euo pipefail

usage() {
  echo "usage: [PRIME_PASS=...] ./prime.sh [--push-only] <machine-hostname-or-ip> [ssh-user]" >&2
  exit 1
}
die() { echo "$@" >&2; exit 1; }

# By default this also switches the machine to the build it pushed (issue
# #106): `switch` there registers and activates that store path with no
# flake evaluation on the CB1. --push-only stops after recording it, so
# `switch` can be run on the machine later.
PUSH_ONLY=
if [ "${1:-}" = --push-only ]; then PUSH_ONLY=1; shift; fi

HOST="${1:-}"; [ -n "$HOST" ] || usage
SSH_USER="${2:-tricca}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO=/opt/cb1-autopipette
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Every SSH connection to the machine, nix copy's included, runs `ssh` from
# PATH, so a password wrapper (below) covers them all. Remote commands are
# strings expanded here on purpose, hence SC2029.
# shellcheck disable=SC2086,SC2029  # NIX_SSHOPTS is a word list by design
rssh() { ssh ${NIX_SSHOPTS:-} "$SSH_USER@$HOST" "$@"; }

# Run $1 as root on the machine. sudo takes the password from stdin (-S);
# the root shell then discards everything up to the marker line, so the
# script runs the same whether sudo needed the password or not, never sees
# the password, and no TTY is needed (the old `ssh -t` step was why prime.sh
# couldn't run from a script).
ROOT_MARK=__PRIME_ROOT_SCRIPT__
as_root() {
  { if [ -n "$PASS" ]; then printf '%s\n' "$PASS"; fi
    printf '%s\n%s\n' "$ROOT_MARK" "$1"; } |
    rssh "sudo -S -p '' bash -c 'while IFS= read -r l; do [ \"\$l\" != $ROOT_MARK ] || exec bash -c \"\$(cat)\" </dev/null; done; exit 97'"
}

echo "==> [1/5] checking workstation can build aarch64-linux (emulation)"
if ! nix show-config 2>/dev/null | grep -E "^extra-platforms" | grep -q aarch64-linux; then
  cat >&2 <<'EOF'
workstation is missing aarch64-linux build support -- one-time setup:
  sudo apt-get install -y qemu-user-static binfmt-support
  echo 'extra-platforms = aarch64-linux' | sudo tee -a /etc/nix/nix.custom.conf
  sudo systemctl restart nix-daemon
EOF
  exit 1
fi

echo "==> [2/5] logging in to $SSH_USER@$HOST and syncing its checkout with this one"
PASS=${PRIME_PASS:-}
unset PRIME_PASS
KEY_AUTH=
# shellcheck disable=SC2086  # NIX_SSHOPTS is a word list by design
if ssh ${NIX_SSHOPTS:-} -o BatchMode=yes -o ConnectTimeout=10 "$SSH_USER@$HOST" true 2>/dev/null; then
  KEY_AUTH=1
fi
# Ask now, before the long build, and only if something will need it: SSH
# without a key, or sudo that isn't already passwordless.
if [ -z "$PASS" ] && { [ -z "$KEY_AUTH" ] || ! rssh sudo -n true 2>/dev/null; }; then
  (exec </dev/tty) 2>/dev/null ||
    die "    $SSH_USER@$HOST needs a password and there's no terminal to ask on: set PRIME_PASS."
  printf '    %s@%s password (SSH and sudo): ' "$SSH_USER" "$HOST" >/dev/tty
  IFS= read -rs PASS </dev/tty
  echo >/dev/tty
fi
SSHPASS_WRAPPED=
if [ -z "$KEY_AUTH" ]; then
  if [ -n "$PASS" ] && command -v sshpass >/dev/null; then
    mkdir "$WORK/bin"
    printf '#!/bin/sh\nexec sshpass -e %s "$@"\n' "$(command -v ssh)" >"$WORK/bin/ssh"
    chmod +x "$WORK/bin/ssh"
    export SSHPASS="$PASS" PATH="$WORK/bin:$PATH"
    SSHPASS_WRAPPED=1
  else
    echo "    (no SSH key auth and no sshpass: ssh will ask for the password on every connection;" >&2
    echo "     'ssh-copy-id $SSH_USER@$HOST' or installing sshpass fixes that)" >&2
  fi
fi
if [ -n "$PASS" ] && ! printf '%s\n' "$PASS" | rssh "sudo -k; sudo -S -p '' true" 2>/dev/null; then
  die "    $SSH_USER@$HOST rejected the password (SSH login or sudo)."
fi

# The machine's `switch` builds ITS checkout's systemConfigs.default. If
# that isn't the exact tree built here, the push below (tens of minutes
# over a hotspot for a fresh machine) primes a closure switch never asks
# for, and switch still refuses with "Not primed yet". Uncommitted edits to
# tracked files count too: a git flake builds them, and the machine can't
# have them. The machine's repo is root-owned, hence safe.directory.
if ! git -C "$REPO_DIR" diff --quiet HEAD; then
  echo "    workstation checkout has uncommitted changes to tracked files --" >&2
  echo "    the machine can't have those; commit them, or stash." >&2
  exit 1
fi
LOCAL_REV=$(git -C "$REPO_DIR" rev-parse HEAD)
remote_rev() { rssh git -c safe.directory=$REPO -C $REPO rev-parse HEAD; }
REMOTE_REV=$(remote_rev) || die "    couldn't read $REPO's commit on $HOST (not cloned yet?)"
if [ "$LOCAL_REV" != "$REMOTE_REV" ]; then
  # Fast-forward only: the machine must be strictly behind this checkout.
  # Ahead or diverged means someone committed there -- a human decides.
  if ! git -C "$REPO_DIR" cat-file -e "$REMOTE_REV^{commit}" 2>/dev/null ||
     ! git -C "$REPO_DIR" merge-base --is-ancestor "$REMOTE_REV" "$LOCAL_REV"; then
    die "    $HOST is at ${REMOTE_REV:0:7}, which isn't behind ${LOCAL_REV:0:7} here (ahead or
    diverged). Sort that out by hand, then re-run."
  fi
  echo "    $HOST at ${REMOTE_REV:0:7}, behind; fast-forwarding it to ${LOCAL_REV:0:7}"
  # The commits go over this SSH link, so the machine needn't reach GitHub.
  git -C "$REPO_DIR" bundle create -q "$WORK/sync.bundle" "$REMOTE_REV..HEAD"
  # shellcheck disable=SC2016  # expands on the machine
  REMOTE_BUNDLE=$(rssh 'f=$(mktemp /tmp/prime-sync.XXXXXX) && cat >"$f" && echo "$f"' <"$WORK/sync.bundle")
  as_root "set -e
    trap 'rm -f $REMOTE_BUNDLE' EXIT
    cd $REPO
    if [ -n \"\$(git status --porcelain --untracked-files=no)\" ]; then
      echo '    $REPO on $HOST has uncommitted changes; not touching it.' >&2; exit 1
    fi
    git fetch -q $REMOTE_BUNDLE HEAD
    git merge -q --ff-only $LOCAL_REV" || die "    couldn't fast-forward $HOST's checkout."
  [ "$(remote_rev)" = "$LOCAL_REV" ] || die "    $HOST's checkout still isn't at ${LOCAL_REV:0:7}."
fi
echo "    both at ${LOCAL_REV:0:7}"

echo "==> [3/5] building systemConfigs.default (aarch64-linux, via emulation)"
OUT_PATH=$(nix build "$REPO_DIR"#systemConfigs.default --print-out-paths)
echo "    built: $OUT_PATH"

echo "==> [4/5] pushing to $SSH_USER@$HOST"
# Needs $SSH_USER in the target's `nix.settings.trusted-users` (see
# modules/nix-settings.nix) or the daemon on the far end rejects the push.
# A machine bootstrapped before this repo's bootstrap.sh gained its own
# trusted-users step (2026-09-08) won't have this yet -- give a clear fix
# instead of raw Nix noise if that's what's actually wrong.
#
# nix copy prints nothing while it works (its output is captured below for
# the trust-error check), and a full closure into a fresh machine's empty
# store is ~3 GiB -- tens of silent minutes over a phone hotspot. Run it in
# the background behind a throbber instead -- but only with non-interactive
# (key) SSH auth: a password prompt would land mid-throbber and get drawn
# over. Sharing a pre-authenticated master connection doesn't work around
# that: nix passes `-S none` to ssh, which overrides any ControlPath.
COPY_LOG="$WORK/copy.log"
# shellcheck disable=SC2086  # NIX_SSHOPTS is a word list by design
if [ -t 2 ] && [ -n "$KEY_AUTH$SSHPASS_WRAPPED" ]; then
  if [ -n "$KEY_AUTH" ]; then COPY_OPTS="${NIX_SSHOPTS:-} -o BatchMode=yes"; else COPY_OPTS="${NIX_SSHOPTS:-}"; fi
  NIX_SSHOPTS="$COPY_OPTS" \
    nix copy --to "ssh://$SSH_USER@$HOST" "$OUT_PATH" >"$COPY_LOG" 2>&1 &
  COPY_PID=$!
  # Bytes sent = the ssh child's write counter. Only an upper bound is known
  # for the total: paths the machine already has are skipped.
  CLOSURE_MIB=$(( $(nix path-info -S "$OUT_PATH" | awk '{print $2}') / 1048576 ))
  FRAMES="|/-\\"; i=0; START=$SECONDS
  while kill -0 "$COPY_PID" 2>/dev/null; do
    # ssh is nix's child, or sshpass's (the password wrapper) under it.
    SSH_PID=$(pgrep -P "$COPY_PID" -x ssh | head -1 || true)
    if [ -z "$SSH_PID" ] && SP=$(pgrep -P "$COPY_PID" -x sshpass | head -1) && [ -n "$SP" ]; then
      SSH_PID=$(pgrep -P "$SP" -x ssh | head -1 || true)
    fi
    SENT=$(awk '/^wchar/{print $2}' "/proc/${SSH_PID:-0}/io" 2>/dev/null || echo 0)
    printf '\r    %s pushing... %dm%02ds, %d MiB sent (full closure: %d MiB)' \
      "${FRAMES:i++%4:1}" $(( (SECONDS - START) / 60 )) $(( (SECONDS - START) % 60 )) \
      $(( ${SENT:-0} / 1048576 )) "$CLOSURE_MIB" >&2
    sleep 0.25
  done
  printf '\r\033[K' >&2
  COPY_CMD=(wait "$COPY_PID")
else
  [ -t 2 ] && echo "    (no SSH key auth or sshpass for $HOST -- no progress shown)" >&2
  COPY_CMD=(nix copy --to "ssh://$SSH_USER@$HOST" "$OUT_PATH")
fi
if ! "${COPY_CMD[@]}" >>"$COPY_LOG" 2>&1; then
  COPY_OUT=$(cat "$COPY_LOG")
  echo "$COPY_OUT" >&2
  # ssh's own login failure ("user@host: Permission denied (publickey,...)")
  # also says "permission denied" -- rule it out before blaming Nix trust.
  if echo "$COPY_OUT" | grep -q "Permission denied ("; then
    echo >&2
    echo "SSH login to $SSH_USER@$HOST failed -- check the password/key, not Nix trust." >&2
  elif echo "$COPY_OUT" | grep -qiE "signature|trusted|not allowed|permission denied"; then
    cat >&2 <<EOF

Looks like a trust problem, not a network one: $SSH_USER isn't a trusted
Nix user on $HOST yet. Fix on $HOST (over SSH):
    echo "trusted-users = root $SSH_USER" | sudo tee -a /etc/nix/nix.custom.conf
    sudo systemctl restart nix-daemon
then re-run this script. (bootstrap.sh does this automatically as of
2026-09-08 -- this only bites a machine bootstrapped before that, or one
where prime.sh is run out of the documented order.)
EOF
  fi
  exit 1
fi
echo "    pushed: $OUT_PATH"

# Record what was pushed, with the commit it was built from: `switch` on the
# machine activates exactly this path, and refuses if $REPO has since moved
# to another commit.
RECORD="mkdir -p /var/lib/tricca-switch && printf '%s\n' 'path=$OUT_PATH' 'commit=$LOCAL_REV' >/var/lib/tricca-switch/primed"
if [ -n "$PUSH_ONLY" ]; then
  echo "==> [5/5] recording the build on $HOST (--push-only: not switching)"
  as_root "$RECORD"
  echo "==> done -- on $HOST, run: switch"
  exit 0
fi
echo "==> [5/5] switching $HOST to it (detached there; this only follows the log)"
as_root "$RECORD && bash -lc switch"
