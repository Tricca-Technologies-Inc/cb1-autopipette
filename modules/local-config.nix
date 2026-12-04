# Operator access to the machine's local config root (system profiles,
# deck/drawer locations, per-rig protocols). tapd runs as pipette and reads
# it at pipette's ~/.config/tricca-autopipette; the operator logs in as
# tricca and expects the same path in their own home. So:
#
# - tricca joins the pipette group, and the root is group-writable with
#   setgid directories, so files either account creates stay editable by
#   both;
# - tapd runs with UMask=0002, so files it writes (kiosk Settings,
#   save_locations, calibration) stay group-writable too (it also keeps an
#   existing file's mode, Tricca_AutoPipette#316);
# - ~tricca/.config/tricca-autopipette links to the real root, which stays
#   with the service rather than inside a login account's home;
# - git trusts the root for every user (it's owned by pipette, so tricca's
#   git would otherwise refuse it as "dubious ownership").
#
# Making the root a git checkout of the machine's branch in the
# local-config repo needs a per-machine deploy key, so it's the
# `local-config setup` helper (scripts/local-config.sh), not this module.
{ lib, pkgs, ... }:
let
  user = "pipette";
  operator = "tricca";
  root = "/var/lib/autopipette/.config/tricca-autopipette";
in
{
  config = {
    systemd.services.tapd = {
      serviceConfig.UMask = "0002";
      path = [
        pkgs.findutils
        pkgs.gnugrep
      ];
      # After tapd.nix's own preStart (its chown -R leaves groups alone).
      # usermod and getent are the host's: they edit and read Armbian's
      # own /etc/passwd and /etc/group.
      preStart = lib.mkAfter ''
        mkdir -p ${root}/protocols
        chown -R ${user}:${user} ${root}
        chmod -R g+rwX ${root}
        find ${root} -type d -exec chmod g+s {} +
        if /usr/bin/getent passwd ${operator} >/dev/null; then
          id -nG ${operator} | grep -qw ${user} || /usr/sbin/usermod -aG ${user} ${operator}
          home=$(/usr/bin/getent passwd ${operator} | cut -d: -f6)
          install -d -o ${operator} -g ${operator} "$home/.config"
          link="$home/.config/tricca-autopipette"
          if [ -L "$link" ] || [ ! -e "$link" ]; then
            ln -sfn ${root} "$link"
          else
            echo "local-config: $link is a real directory, not linking it to ${root}" >&2
          fi
        fi
      '';
    };

    environment.etc."gitconfig".text = ''
      [safe]
      	directory = ${root}
    '';
  };
}
