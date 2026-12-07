#!/usr/bin/env bash
# One-shot setup of a Windows workstation for working on the AutoPipette,
# run in WSL from this repo's checkout:
#
#   ~/cb1-autopipette/workstation/setup.sh [rig=ip ...]
#
# Default rig: nick=192.168.0.111. Safe to run again: each step checks first
# and skips what's done. Afterwards, double-click the "AutoPipette" desktop
# shortcut: one VS Code window with the Tricca_AutoPipette code (here, in
# WSL) and each rig's local config (on the rig, mounted over SSH) side by
# side in the explorer, all editable.
#
# WSL:
#   - apt: gh, sshfs (asks for your WSL password once);
#   - gh signed in; Tricca_AutoPipette, cb1-autopipette and
#     tricca-autopipette-local-config cloned into ~;
#   - Tricca_AutoPipette's dev environment: uv, `uv sync --extra dev` and
#     its git hooks (AGENTS.md "Workflow");
#   - an SSH key, a `Host <rig>` entry per rig, the key copied to each rig
#     (asks for the rig's password once);
#   - git: trusts the mounted rig folders, and pushes a rig's commits to
#     GitHub with your gh login (the rig's own `github-local-config` remote
#     name is the rig's deploy key, which only the rig has);
#   - /etc/tricca-autopipette/schemas as a mount point, so local-config's
#     .vscode settings find the rig's schemas at the same path as on the rig;
#   - ~/autopipette.code-workspace, the two-folder workspace.
# Windows (WSL can run powershell.exe/cmd.exe):
#   - VS Code (winget, if missing) and its WSL extension;
#   - the "AutoPipette" desktop shortcut, which runs workstation/open.sh.
#
# Prime/switch setup (Nix, aarch64 emulation) is separate: README,
# "Updating machines after an app change".
set -euo pipefail

ORG=Tricca-Technologies-Inc
REPOS=(Tricca_AutoPipette cb1-autopipette tricca-autopipette-local-config)
RIGS=("${@:-nick=192.168.0.111}")
CONF="$HOME/.config/tricca-workstation"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

say() { echo "==> $*"; }
note() { echo "    $*"; }
win() { powershell.exe -NoProfile -NonInteractive -Command "$1" | tr -d '\r'; }

if ! grep -qi microsoft /proc/version 2>/dev/null; then
  echo "Run this inside WSL on the Windows workstation." >&2
  exit 1
fi

say "Packages (gh, sshfs)"
missing=()
command -v gh >/dev/null || missing+=(gh)
command -v sshfs >/dev/null || missing+=(sshfs)
if [ ${#missing[@]} -gt 0 ]; then
  sudo apt-get update -qq && sudo apt-get install -y -qq "${missing[@]}"
fi

say "GitHub and repositories"
gh auth status >/dev/null 2>&1 || gh auth login --git-protocol https --web
gh auth setup-git
for repo in "${REPOS[@]}"; do
  if [ -d "$HOME/$repo/.git" ]; then
    note "$repo: already cloned"
  else
    gh repo clone "$ORG/$repo" "$HOME/$repo"
  fi
done

say "Tricca_AutoPipette dev environment"
if ! command -v uv >/dev/null; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi
(
  cd "$HOME/Tricca_AutoPipette"
  uv sync --extra dev
  uv run pre-commit install --install-hooks -t pre-commit -t pre-push -t commit-msg
)

say "SSH to the rigs"
mkdir -p "$HOME/.ssh" "$CONF"
chmod 700 "$HOME/.ssh"
[ -f "$HOME/.ssh/id_ed25519" ] || ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519"
touch "$HOME/.ssh/config"
: >"$CONF/rigs"
for rig in "${RIGS[@]}"; do
  name=${rig%%=*} ip=${rig#*=}
  echo "$name" >>"$CONF/rigs"
  if ! grep -q "^Host $name\$" "$HOME/.ssh/config"; then
    printf '\nHost %s\n  HostName %s\n  User tricca\n  ServerAliveInterval 15\n' "$name" "$ip" >>"$HOME/.ssh/config"
    note "$name: added to ~/.ssh/config ($ip)"
  fi
  # Share one connection per rig (#120): the folder's tasks and sshfs then
  # skip the 1.5-2 s handshake after the first. A second Host block adds
  # these to an entry made by an older setup.sh, too.
  if ! grep -q "^# tricca: share connections to $name\$" "$HOME/.ssh/config"; then
    printf '\n# tricca: share connections to %s\nHost %s\n  ControlMaster auto\n  ControlPath ~/.ssh/cm-%%C\n  ControlPersist 10m\n' \
      "$name" "$name" >>"$HOME/.ssh/config"
    note "$name: SSH connection sharing on"
  fi
  if ssh -o BatchMode=yes -o ConnectTimeout=5 "$name" true 2>/dev/null; then
    note "$name: key already accepted"
  else
    note "$name: copying the key; enter tricca's password on $name"
    ssh-copy-id -i "$HOME/.ssh/id_ed25519.pub" "$name" || note "$name: not reachable now; re-run when it is"
  fi
  mkdir -p "$HOME/rigs/$name"
  git config --global --get-all safe.directory | grep -qx "$HOME/rigs/$name" \
    || git config --global --add safe.directory "$HOME/rigs/$name"
done
# A rig's checkout names its remote after its own deploy key; from here,
# push with the gh login instead.
git config --global url."https://github.com/".insteadOf "ssh://git@github-local-config/"

say "Schema mount point"
if [ ! -d /etc/tricca-autopipette/schemas ]; then
  sudo mkdir -p /etc/tricca-autopipette/schemas
  sudo chown "$USER:" /etc/tricca-autopipette/schemas
fi

say "Workspace"
{
  echo '{'
  echo '  "folders": ['
  echo '    { "name": "TAP code", "path": "Tricca_AutoPipette" },'
  sep=''
  while read -r name; do
    printf '%s    { "name": "%s config", "path": "rigs/%s" }' "$sep" "$name" "$name"
    sep=$',\n'
  done <"$CONF/rigs"
  printf '\n  ]\n}\n'
} >"$HOME/autopipette.code-workspace"
note "$HOME/autopipette.code-workspace"

say "VS Code (Windows)"
codecmd=$(win "\$c = Get-Command code.cmd -ErrorAction SilentlyContinue; if (\$c) { \$c.Source } else { '' }")
if [ -z "$codecmd" ]; then
  win "winget install -e --id Microsoft.VisualStudioCode --accept-package-agreements --accept-source-agreements" || true
  # shellcheck disable=SC2016  # $env: is PowerShell's, not bash's
  codecmd=$(win '"$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd"')
fi
if cmd.exe /c "\"$codecmd\" --install-extension ms-vscode-remote.remote-wsl --force" >/dev/null 2>&1; then
  note "WSL extension installed"
else
  note "install the WSL extension from VS Code's Extensions view"
fi

say "Desktop shortcut"
win "\$s = (New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Desktop') + '\\AutoPipette.lnk');
     \$s.TargetPath = \"\$env:WINDIR\\System32\\wsl.exe\";
     \$s.Arguments = '-d $WSL_DISTRO_NAME -e bash -lc $HERE/open.sh';
     \$s.WindowStyle = 7; \$s.Save()"
note "AutoPipette (on the Windows desktop)"

say "Done. Double-click AutoPipette on the desktop."
