# Tricca AutoPipette — FastAPI backend the kiosk points at.
#
# Replaces the current launch:
#   ~/Documents/Tricca_AutoPipette/venv/bin/uvicorn main:app \
#     --host 0.0.0.0 --port 8000 --app-dir .../autopipette_kiosk &
# The trailing `&` meant nothing supervised the process; systemd now restarts
# it on crash and orders it in the boot chain.
#
# --host 127.0.0.1: no auth on this API at all (unauthenticated POST
# /run or /home moves the gantry and drives the syringe). Kiosk browser
# is the only client and it's on-box (modules/kiosk.nix hits
# 127.0.0.1:8000). nginx serves it to the lab network on :80, like
# Mainsail (#149, same no-login exposure, owner's choice). See
# Tricca_AutoPipette ADR-0002 and issue #32.
{
  pkgs,
  triccaEnv,
  tricca-src,
  ...
}:
let
  user = "pipette";
  port = 8000; # keep in sync with modules/kiosk.nix and modules/mainsail.nix
  # The kiosk answers to loopback, any IP address, and these names
  # (Tricca_AutoPipette#384/#389): the rig's hostname and <hostname>.local, as
  # reached through nginx on :80 (#149). Never a wildcard: names are the
  # DNS-rebinding guard. Addresses aren't listed: Wi-Fi can come up after the
  # kiosk starts, and DHCP can move them.
  start = pkgs.writeShellScript "autopipette-start" ''
    name=$(cat /proc/sys/kernel/hostname)
    export AUTOPIPETTE_KIOSK_ALLOWED_HOSTS="$name,$name.local"
    exec ${triccaEnv}/bin/uvicorn autopipette_kiosk.main:app \
      --host 127.0.0.1 --port ${toString port}
  '';
in
{
  config = {
    systemd.services.autopipette = {
      description = "Tricca AutoPipette FastAPI backend";
      wantedBy = [ "multi-user.target" ];
      after = [
        "moonraker.service"
        "network.target"
        "tapd.service"
      ];
      wants = [ "moonraker.service" ];
      requires = [ "tapd.service" ];
      preStart = ''
        mkdir -p /var/lib/autopipette
        # Seed protocols from the pinned source once; operators add/edit
        # .pipette files here at runtime, so never overwrite after that
        if [ ! -d /var/lib/autopipette/protocols ]; then
          cp -r ${tricca-src}/protocols /var/lib/autopipette/protocols
          chmod -R u+w /var/lib/autopipette/protocols
        fi
        chown -R ${user} /var/lib/autopipette
      '';
      serviceConfig = {
        User = user;
        ExecStart = start;
        WorkingDirectory = "/var/lib/autopipette";
        Restart = "always";
        RestartSec = 5;
        PermissionsStartOnly = true;
      };
    };
  };
}
