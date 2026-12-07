# `tap-branch` (issue #123, scripts/tap-branch.sh): run tapd and the kiosk
# from a Tricca_AutoPipette branch without a rebuild, until `tap-branch
# --pinned` or the next reboot. Linked into /usr/local/bin rather than added
# to systemPackages, so `ssh -t <rig> tap-branch <branch>` works from a
# workstation as well as a login shell (hard-won rule 12).
{ tapBranchTool, ... }:
{
  config.systemd.tmpfiles.rules = [ "L+ /usr/local/bin/tap-branch - - - - ${tapBranchTool}" ];
}
