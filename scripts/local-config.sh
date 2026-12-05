#!/usr/bin/env bash
# The `local-config` shell helper (modules/aliases.nix): makes this
# machine's local config root a git checkout of its branch in the private
# Tricca-Technologies-Inc/tricca-autopipette-local-config repo. Run as the
# operator (tricca), not root; modules/local-config.nix gives tricca group
# access to the root and links it at ~/.config/tricca-autopipette.
#
#   local-config setup [branch]  make the deploy key if missing, then turn
#                                the root into a checkout of [branch]
#                                (default: this machine's hostname)
#   local-config status          the checkout's branch and changes, and the
#                                deploy key
#
# The deploy key (~/.ssh/tricca-local-config) is per machine and is added
# to the repo from a workstation with write access, so the machine can pull
# and push its own branch and nothing else. `setup` prints the command.
#
# An existing root keeps its files: `setup` points the checkout at the
# branch without touching the working tree, so any difference from the
# branch shows up in `git status` to review, commit or discard.
#
# LOCAL_ROOT, REMOTE, SSH_DIR, REQUIRE_GROUP, SHARED and HOSTNAME_CMD
# override the real values; only the tests use them (a build sandbox can't
# set the setgid bit --shared=group needs).
set -euo pipefail

REPO=Tricca-Technologies-Inc/tricca-autopipette-local-config
HOST_ALIAS=github-local-config
LOCAL_ROOT="${LOCAL_ROOT:-/var/lib/autopipette/.config/tricca-autopipette}"
SSH_DIR="${SSH_DIR:-$HOME/.ssh}"
KEY="$SSH_DIR/tricca-local-config"
REMOTE="${REMOTE:-git@$HOST_ALIAS:$REPO.git}"
REQUIRE_GROUP="${REQUIRE_GROUP-pipette}"
HOSTNAME_CMD="${HOSTNAME_CMD:-hostname}"
SHARED="${SHARED:-group}"

say() { echo "    $*"; }
warn() { echo "    $*" >&2; }

ensure_key() {
  mkdir -p "$SSH_DIR"
  chmod 700 "$SSH_DIR"
  if [ ! -f "$KEY" ]; then
    ssh-keygen -q -t ed25519 -N "" -C "$($HOSTNAME_CMD) local-config" -f "$KEY"
    say "made deploy key $KEY"
  fi
  if ! grep -q "^Host $HOST_ALIAS\$" "$SSH_DIR/config" 2>/dev/null; then
    cat >>"$SSH_DIR/config" <<EOF

Host $HOST_ALIAS
  HostName github.com
  User git
  IdentityFile $KEY
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
EOF
    chmod 600 "$SSH_DIR/config"
  fi
  # GitHub answers a key it knows with "successfully authenticated" and
  # exit 1, since it offers no shell; under pipefail, piping ssh into grep
  # would read that exit as a refusal, so capture first.
  local answer
  answer=$(ssh -T "git@$HOST_ALIAS" 2>&1 || true)
  if ! grep -q "successfully authenticated" <<<"$answer"; then
    warn "GitHub doesn't accept this machine's deploy key yet. From a workstation"
    warn "with write access to $REPO, run:"
    warn ""
    warn "  gh repo deploy-key add - --allow-write --title \"$($HOSTNAME_CMD) local-config\" -R $REPO <<'KEY'"
    warn "  $(cat "$KEY.pub")"
    warn "  KEY"
    warn ""
    warn "then re-run: local-config setup"
    return 1
  fi
}

setup() {
  local branch=${1:-$($HOSTNAME_CMD)}
  if [ -n "$REQUIRE_GROUP" ] && ! id -nG | grep -qw "$REQUIRE_GROUP"; then
    warn "This login isn't in the $REQUIRE_GROUP group yet. Log out and back in"
    warn "(the group was added by the last switch), then re-run: local-config setup"
    return 1
  fi
  case "$REMOTE" in
    git@"$HOST_ALIAS":*) ensure_key ;;
  esac

  cd "$LOCAL_ROOT"
  if [ ! -d .git ]; then
    git init -q --shared="$SHARED" -b "$branch"
    git remote add origin "$REMOTE"
  fi
  git config user.name >/dev/null || git config user.name "$($HOSTNAME_CMD) operator"
  git config user.email >/dev/null || git config user.email "tricca@$($HOSTNAME_CMD)"
  git fetch -q origin

  if ! git rev-parse -q --verify HEAD >/dev/null; then
    # A fresh checkout over existing files: move the branch, not the files.
    if git rev-parse -q --verify "origin/$branch" >/dev/null; then
      git reset -q "origin/$branch"
      git branch -q --set-upstream-to "origin/$branch"
      say "checked out $branch over the existing files"
    else
      git reset -q origin/main
      say "$branch isn't in the repo yet: started it from main."
      say "Review, commit, then: git push -u origin $branch"
    fi
  else
    say "already a checkout ($(git branch --show-current))"
  fi
  git status -sb
}

status() {
  cd "$LOCAL_ROOT"
  if [ ! -d .git ]; then
    say "$LOCAL_ROOT isn't a checkout yet: run local-config setup"
  else
    git status -sb
  fi
  if [ -f "$KEY.pub" ]; then
    say "deploy key: $(ssh-keygen -lf "$KEY.pub")"
  else
    say "no deploy key yet"
  fi
}

case "${1:-}" in
  setup)
    shift
    setup "$@"
    ;;
  status) status ;;
  *)
    echo "usage: local-config setup [branch] | local-config status" >&2
    exit 2
    ;;
esac
