# `tap-branch` (issues #123, #129, scripts/tap-branch.sh): run tapd and the
# kiosk from a Tricca_AutoPipette branch without a rebuild, until
# `tap-branch --pinned` or the next reboot. Linked into /usr/local/bin
# rather than added to systemPackages, so `ssh -t <rig> tap-branch <branch>`
# works from a workstation as well as a login shell (hard-won rule 12).
#
# The sudoers rule lets the kiosk's backend (user pipette) run the --list
# and --detach forms for the Settings branch switch. `mode` makes
# system-manager copy the file rather than link it into the store
# (hard-won rule 10), with the 0440 sudo expects.
{ tapBranchTool, ... }:
{
  config = {
    systemd.tmpfiles.rules = [ "L+ /usr/local/bin/tap-branch - - - - ${tapBranchTool}" ];
    environment.etc."sudoers.d/tap-branch" = {
      source = ./tap-branch.sudoers;
      mode = "0440";
    };
  };
}
