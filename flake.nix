{
  description = "Tricca AutoPipette — declarative CB1 (Armbian) system configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    system-manager = {
      url = "github:numtide/system-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # AutoPipette source, pinned by flake.lock (bump: nix flake update tricca-src)
    tricca-src = {
      url = "github:Tricca-Technologies-Inc/Tricca_AutoPipette";
      flake = false;
    };
    # Klipper config set (printer.cfg + includes), pinned like everything else
    printer-cfgs = {
      url = "github:Tricca-Technologies-Inc/Tricca_Autopipette_Configs";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      system-manager,
      tricca-src,
      printer-cfgs,
      ...
    }:
    let
      system = "aarch64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      tricca-autopipette = pkgs.callPackage ./pkgs/tricca-autopipette.nix { src = tricca-src; };
      # One interpreter env holding uvicorn + the app and all its deps.
      # This replaces the venv at ~/Documents/Tricca_AutoPipette/venv.
      triccaEnv = pkgs.python3.withPackages (ps: [
        tricca-autopipette
        ps.uvicorn
      ]);
      # `tap` on every shell's PATH (issue #74): one binary, not triccaEnv
      # itself, whose python3/uvicorn would shadow Armbian's for everyone.
      # The single entry point for tty2 (modules/tricca-console.nix) and
      # SSH alike, so the env below can't drift between two copies.
      # AUTOPIPETTE_REPO_ROOT: tricca_autopipette's path defaults assume a
      # src-layout checkout, which breaks for an installed package (see
      # modules/tapd.nix) -- applies to `tap` too, not just tapd.
      tapCli = pkgs.writeShellScriptBin "tap" ''
        export AUTOPIPETTE_REPO_ROOT=/var/lib/autopipette
        exec ${triccaEnv}/bin/tap "$@"
      '';
      # nixpkgs' klipper-firmware, made reproducible. Klipper stamps a version
      # string into every image (klipper.bin's embedded data dictionary).
      # Outside a git checkout -- always the case under Nix -- it falls back
      # to "?" plus the build time and hostname, so no two builds of the
      # same pin hash the same. Use the version klippy itself reports
      # instead: nixpkgs writes "<version>-NixOS" into klippy's .version.
      klipperFirmware =
        args:
        (pkgs.klipper-firmware.override args).overrideAttrs (old: {
          postPatch = old.postPatch + ''
            echo "${pkgs.klipper.version}-NixOS" > klippy/.version
            substituteInPlace scripts/buildcommands.py \
              --replace-fail "    if not cleanbuild:" "    if False:"
          '';
        });
      # Host MCU: klipper.elf built for the "Linux process" target, running on
      # the CB1 itself (printer.cfg: [mcu CB1] serial=/tmp/klipper_host_mcu).
      # Built from the SAME pinned klipper source as klippy, so host-MCU and
      # klippy protocol versions can never mismatch.
      #
      # nixpkgs' klipper-firmware sets dontFixup, so klipper.elf is never
      # stripped: its debug info keeps the include paths of gcc, glibc-dev
      # and linux-headers, pulling ~250 MiB of build toolchain into the
      # runtime closure (issue #30). Strip it at the end of installPhase.
      klipperHostMcu =
        (klipperFirmware {
          mcu = "host";
          firmwareConfig = ./config/klipper-host-mcu.config;
        }).overrideAttrs
          (old: {
            installPhase = old.installPhase + ''
              ''${STRIP:-strip} --strip-debug $out/klipper.elf
            '';
            disallowedReferences = [ pkgs.stdenv.cc.cc ];
          });
      # Manta M8P V2.0 board firmware, built from the SAME pinned Klipper
      # source as klippy/klipperHostMcu -- keeps the physical board's
      # firmware from drifting out of sync with the host (see README field
      # notes: "MCU has deprecated code" means the board needs reflashing).
      # Flashing itself is still manual; this only produces the binary.
      #
      # Ships only klipper.bin (all flash-manta writes): the build's
      # klipper.elf carries debug-info paths into gcc-arm-embedded, which
      # dragged the whole ~1 GiB ARM toolchain onto every machine (#30).
      mantaFirmware =
        pkgs.runCommand "klipper-firmware-manta-m8p-v2-bin"
          {
            disallowedReferences = [ pkgs.gcc-arm-embedded ];
          }
          ''
            install -Dm444 ${
              klipperFirmware {
                mcu = "manta-m8p-v2";
                firmwareConfig = ./config/klipper-manta-mcu.config;
              }
            }/klipper.bin $out/klipper.bin
          '';
      # BTT Octopus V1.1 (non-Pro, STM32F446) board firmware -- the second
      # USB MCU (`[mcu octopus]`, plate drawers) from the AutoPipette axis
      # expansion plan. Same pattern and same pinned Klipper source as
      # mantaFirmware, so this board can't drift from the host either.
      # Kconfig copied verbatim from the plan's
      # reference/firmware/octopus-v1.1-f446.config (Tricca_AutoPipette
      # docs/plans/axis-expansion): 32 KiB bootloader, 12 MHz crystal.
      #
      # Ships only klipper.bin, for the same reason as mantaFirmware (#30).
      octopusFirmware =
        pkgs.runCommand "klipper-firmware-octopus-v1.1-f446-bin"
          {
            disallowedReferences = [ pkgs.gcc-arm-embedded ];
          }
          ''
            install -Dm444 ${
              klipperFirmware {
                mcu = "octopus-v1.1-f446";
                firmwareConfig = ./config/klipper-octopus-mcu.config;
              }
            }/klipper.bin $out/klipper.bin
          '';
      # Board-selection scripts for flash-manta/flash-octopus, separate so
      # checks.mcu-select can exercise them against fake devices (#50).
      mcuSelect = import ./pkgs/mcu-select.nix { inherit pkgs; };
      # `switch` invokes the system-manager CLI via `nix run`, which floats
      # to numtide/system-manager's latest commit unless pinned -- that CLI
      # can drift out of sync with the system-manager LIBRARY pinned below
      # (used to build the config it's activating). Pin the CLI to the exact
      # same rev so `switch` always matches what flake.lock says.
      system-managerRev = system-manager.rev;
      # Dirty-page/ext4-commit I/O tuning, shared between the boot-time
      # io-tuning.service (modules/io-tuning.nix) and `switch`'s own
      # defensive reapplication (modules/aliases.nix) -- one script so the
      # two can never drift out of sync. See modules/io-tuning.nix and
      # docs/incidents/nick-generation-8-upgrade.md for the full rationale
      # and history.
      ioTuningApply = pkgs.writeShellScript "io-tuning-apply" ''
        set -eu
        /usr/sbin/sysctl -w vm.dirty_background_bytes=4194304   # 4 MiB
        /usr/sbin/sysctl -w vm.dirty_bytes=16777216              # 16 MiB
        /usr/sbin/sysctl -w vm.dirty_writeback_centisecs=100     # 1s (was 5s)
        /usr/sbin/sysctl -w vm.dirty_expire_centisecs=500        # 5s (was 30s)
        /usr/bin/mount -o remount,commit=5 /
        # Give the block layer a scheduler at all. nick's default is `none`
        # -- FIFO dispatch with zero read/write fairness, so one write flood
        # parks a queue of multi-second requests in front of every read.
        #
        # Measured on nick 2026-09-03, same 512 MB `dd` under each
        # scheduler. bfq is a PARTIAL improvement, not a fix -- claimed
        # accordingly:
        #   throughput      none 3.0 MB/s   bfq 3.0 MB/s  (no change, as expected)
        #   sshd banner     none timed out  bfq 22/22 answered, worst 6.19s
        #   full ssh cmd    (not measured)  bfq 3/5 timed out at 20s,
        #                                   the 2 that landed took 7.6s
        # So bfq keeps the cheapest path (an already-resident sshd
        # accepting and writing its version string) alive, but a real
        # session -- forking a child, reading keys, PAM, spawning a shell,
        # all of it faulting pages off the same wedged card -- still
        # starves. Kept because it costs nothing and measurably helps, NOT
        # because it solves the freeze. The card is the actual problem
        # (2.5-3.0 MB/s write, ~2.9s average write-request latency, against
        # 23.8 MB/s reads at the bus ceiling); see issue #18 and
        # docs/incidents/nick-generation-8-upgrade.md.
        #
        # mq-deadline is the fallback if bfq isn't built. Best-effort --
        # device name and available schedulers vary, and this must never
        # fail a switch.
        for dev in /sys/block/mmcblk*/queue/scheduler; do
          [ -w "$dev" ] || continue
          if /usr/bin/grep -q bfq "$dev"; then
            echo bfq > "$dev" || :
          elif /usr/bin/grep -q mq-deadline "$dev"; then
            echo mq-deadline > "$dev" || :
          fi
        done
      '';
      # Background health sampler for `switch` -- appends free-memory/
      # loadavg/dirty-page/D-state-process snapshots to a log every 5s,
      # `sync`ing each write so the tail survives a hard freeze (the
      # documented failure mode: every writer on the box, including core
      # daemons, piles into D-state with no warning beforehand). $1 = log
      # file, $2 = stop-file marker -- checked each loop rather than relying
      # on signal delivery through `sudo`, which doesn't forward reliably.
      # See docs/incidents/nick-generation-8-upgrade.md.
      switchHealthSampler = pkgs.writeShellScript "switch-health-sampler" ''
        set -u
        logfile="$1"
        stopfile="$2"
        while [ ! -e "$stopfile" ]; do
          {
            echo "=== $(/usr/bin/date -Iseconds) ==="
            /usr/bin/grep -E 'MemFree|MemAvailable|SwapFree|^Dirty|Writeback' /proc/meminfo
            echo "loadavg: $(</proc/loadavg)"
            echo "-- D-state processes --"
            /usr/bin/ps -eo pid,stat,comm | /usr/bin/awk '$2 ~ /^D/'
          } >> "$logfile"
          /usr/bin/sync
          /usr/bin/sleep 5
        done
        echo "=== sampler stopped at $(/usr/bin/date -Iseconds) ===" >> "$logfile"
      '';
      # Post-switch health summary (issue #69): Klipper state + unit status,
      # run by the `switch` alias. curl/jq from nixpkgs; systemctl,
      # journalctl and coreutils stay the host's (Armbian's systemd).
      switchHealthCheck = pkgs.writeShellScript "switch-health-check" ''
        export PATH=${
          pkgs.lib.makeBinPath [
            pkgs.curl
            pkgs.jq
          ]
        }:$PATH
        exec ${pkgs.bash}/bin/bash ${./scripts/switch-health-check.sh} "$@"
      '';
      # The `switch` alias's detached body (issue #106): registers and
      # activates a primed store path, no flake evaluation on the CB1. Host
      # PATH for systemctl/git/coreutils (rule 1), plus the Nix profile for
      # the nix-env that `register-profile` runs.
      triccaSwitch = pkgs.writeShellScript "tricca-switch" ''
        export PATH=/nix/var/nix/profiles/default/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        export TRICCA_SWITCH_IO_TUNING=${ioTuningApply}
        export TRICCA_SWITCH_SAMPLER=${switchHealthSampler}
        export TRICCA_SWITCH_HEALTH=${switchHealthCheck}
        exec ${pkgs.bash}/bin/bash ${./scripts/tricca-switch.sh} "$@"
      '';
      # The `webcam` helper (issue #81, modules/aliases.nix). v4l2-ctl/curl/jq
      # from nixpkgs; systemctl stays the host's.
      webcamTool = pkgs.writeShellScript "webcam" ''
        export PATH=${
          pkgs.lib.makeBinPath [
            pkgs.v4l-utils
            pkgs.curl
            pkgs.jq
          ]
        }:$PATH
        exec ${pkgs.bash}/bin/bash ${./scripts/webcam.sh} "$@"
      '';
      # JSON Schemas for hand-edited config files (modules/schemas.nix),
      # from the pinned source's exporter, run in the env tapd runs in.
      configSchemas = pkgs.runCommand "tricca-autopipette-config-schemas" { } ''
        ${triccaEnv}/bin/python3 ${tricca-src}/scripts/export_schemas.py $out
      '';
      # The `local-config` helper (modules/local-config.nix): git and ssh
      # from nixpkgs, everything else the host's.
      localConfigTool = pkgs.writeShellScript "local-config" ''
        export PATH=${
          pkgs.lib.makeBinPath [
            pkgs.git
            pkgs.openssh
          ]
        }:$PATH
        exec ${pkgs.bash}/bin/bash ${./scripts/local-config.sh} "$@"
      '';
      # `tap-branch` (issue #123, modules/tap-branch.nix): run tapd and the
      # kiosk from a Tricca_AutoPipette branch without a rebuild. Re-runs
      # itself under sudo; git/curl/jq from nixpkgs, systemctl the host's.
      tapBranchTool = pkgs.writeShellScript "tap-branch" ''
        if [ "$(id -u)" != 0 ]; then
          exec /usr/bin/sudo "$0" "$@"
        fi
        export PATH=${
          pkgs.lib.makeBinPath [
            pkgs.git
            pkgs.curl
            pkgs.jq
          ]
        }:$PATH
        exec ${pkgs.bash}/bin/bash ${./scripts/tap-branch.sh} "$@"
      '';
    in
    {
      # Applied with the `switch` shell alias (modules/aliases.nix), which
      # pins the system-manager CLI to this same flake.lock rev:
      #   sudo -i nix run "github:numtide/system-manager/<rev>" -- switch --flake /opt/cb1-autopipette
      systemConfigs.default = system-manager.lib.makeSystemConfig {
        modules = [
          ./modules/base.nix
          ./modules/networking.nix
          ./modules/klipper.nix
          ./modules/moonraker.nix
          ./modules/mainsail.nix
          ./modules/tapd.nix
          ./modules/autopipette.nix
          ./modules/kiosk.nix
          ./modules/tricca-console.nix
          ./modules/aliases.nix
          ./modules/nix-settings.nix
          ./modules/io-tuning.nix
          ./modules/journal-persist.nix
          ./modules/webcam.nix
          ./modules/local-config.nix
          ./modules/schemas.nix
          ./modules/tap-branch.nix
          ./modules/tailscale.nix
        ];
        specialArgs = {
          inherit
            tricca-autopipette
            triccaEnv
            tapCli
            tricca-src
            printer-cfgs
            klipperHostMcu
            mantaFirmware
            octopusFirmware
            mcuSelect
            system-managerRev
            ioTuningApply
            switchHealthSampler
            switchHealthCheck
            triccaSwitch
            webcamTool
            localConfigTool
            tapBranchTool
            configSchemas
            ;
        };
      };

      checks.${system} = {
        # Proves the env tapd/the kiosk actually run imports the patched aiohttp
        # (pkgs/aiohttp.nix, issue #59), not just that the override evaluates.
        aiohttp-patched = pkgs.runCommand "aiohttp-patched" { } ''
          ${triccaEnv}/bin/python3 -c '
          from importlib.metadata import version
          import aiohttp, yarl
          assert version("aiohttp") == "3.14.5", version("aiohttp")
          assert version("yarl") == "1.25.1", version("yarl")
          '
          touch $out
        '';
        # userborn writes Debian's shells for the two accounts system-manager
        # declares, and no shell package lands in the system profile ahead
        # of Armbian's /bin/bash and /bin/sh (issue #85, modules/base.nix).
        system-shells =
          let
            cfg = self.systemConfigs.default.config;
            shellOf = name: cfg.users.users.${name}.shell;
          in
          assert shellOf "root" == "/bin/bash";
          assert shellOf "nobody" == "/usr/sbin/nologin";
          pkgs.runCommand "system-shells" { } ''
            fail() { echo "FAIL: $*" >&2; exit 1; }
            sw=${cfg.system.path}
            for b in bash sh nologin; do
              [ ! -e "$sw/bin/$b" ] || fail "system profile has bin/$b: it would shadow Armbian's"
            done
            touch $out
          '';
        # tapCli puts exactly one binary on PATH (issue #74): adding
        # triccaEnv to systemPackages instead would shadow the system
        # python3. Also pins the env var tap needs outside a checkout, and
        # checks the whole system profile (not just tapCli) for python3,
        # so a triccaEnv added to systemPackages anywhere else fails too.
        tap-path = pkgs.runCommand "tap-path" { } ''
          fail() { echo "FAIL: $*" >&2; exit 1; }
          sw=${self.systemConfigs.default.config.system.path}
          [ -e "$sw/bin/tap" ] || fail "system profile has no bin/tap"
          for py in python python3 uvicorn; do
            [ ! -e "$sw/bin/$py" ] || fail "system profile has bin/$py: it would shadow Armbian's"
          done
          [ "$(ls ${tapCli}/bin)" = tap ] || fail "bin/ holds more than tap: $(ls ${tapCli}/bin)"
          grep -qx 'export AUTOPIPETTE_REPO_ROOT=/var/lib/autopipette' ${tapCli}/bin/tap \
            || fail "AUTOPIPETTE_REPO_ROOT not set"
          grep -q '^exec ${triccaEnv}/bin/tap "\$@"$' ${tapCli}/bin/tap || fail "arguments not passed through"
          [ -x ${triccaEnv}/bin/tap ] || fail "triccaEnv has no tap"
          touch $out
        '';
        # Board firmware images, built by CI's `nix flake check` directly
        # rather than relying on some helper in systemConfigs.default
        # happening to reference them: octopusFirmware has no consumer
        # until flash-octopus lands (#50), and a firmware that stops
        # building should fail CI either way.
        inherit mantaFirmware octopusFirmware;
        # Runs the flash helpers' board-selection scripts (pkgs/mcu-select.nix)
        # against a fake /dev/serial/by-id holding BOTH boards and a set of
        # fake printer.cfg files. Placeholder serials only -- real MCU IDs
        # never go in this repo.
        mcu-select = pkgs.runCommand "mcu-select" { } ''
          fail() { echo "FAIL: $*" >&2; exit 1; }
          refuses() { if "$@" >/dev/null 2>&1; then fail "expected a refusal: $*"; fi; }

          byid=$PWD/by-id
          mkdir -p "$byid"
          touch "$PWD/ttyACM0" "$PWD/ttyACM1"
          M=$byid/usb-Klipper_stm32h723xx_MANTA00000000-if00
          O=$byid/usb-Klipper_stm32f446xx_OCTOPUS00000-if00
          ln -s "$PWD/ttyACM0" "$M"
          ln -s "$PWD/ttyACM1" "$O"

          # flash-manta: with both boards attached it picks the Manta, never
          # the Octopus.
          [ "$(${mcuSelect.mantaSerial} "$byid")" = "$M" ] || fail "manta-serial with both boards"
          mkdir only-octopus two-mantas
          ln -s "$PWD/ttyACM1" only-octopus/"$(basename "$O")"
          refuses ${mcuSelect.mantaSerial} "$PWD/only-octopus"
          ln -s "$PWD/ttyACM0" two-mantas/usb-Klipper_stm32h723xx_MANTA00000000-if00
          ln -s "$PWD/ttyACM1" two-mantas/usb-Klipper_stm32h723xx_MANTA11111111-if00
          refuses ${mcuSelect.mantaSerial} "$PWD/two-mantas"
          refuses ${mcuSelect.mantaSerial} "$PWD/empty-dir-that-does-not-exist"

          # flash-octopus: the exact [mcu octopus] serial, or a refusal.
          cfg() { printf '%s\n' "$@" > printer.cfg; }
          octo() { ${mcuSelect.octopusSerial} printer.cfg; }
          cfg "[mcu]" "serial: $M" "" "[mcu octopus]" "serial: $O" "restart_method: command"
          [ "$(octo)" = "$O" ] || fail "plain [mcu octopus]"
          cfg "[mcu octopus]" "Serial = $O   # the plate-drawer board" "[mcu]" "serial: $M"
          [ "$(octo)" = "$O" ] || fail "= separator, inline comment, section order"
          cfg "[mcu]" "serial: $M"
          refuses octo # no [mcu octopus] section
          refuses ${mcuSelect.octopusSerial} "$PWD/no-such-printer.cfg"
          cfg "[mcu octopus]" "restart_method: command"
          refuses octo # section without serial
          cfg "[mcu octopus]" "serial:"
          refuses octo # empty serial
          cfg "[mcu octopus]" "restart_method: command" "  serial: $O"
          refuses octo # indented line is a continuation, not a key
          cfg "[mcu]" "serial: $M" "#*# [mcu octopus]" "#*# serial: $O"
          refuses octo # SAVE_CONFIG comment block is not a section
          cfg "[mcu octopus]" "serial: $O" "[mcu octopus]" "serial: $O"
          refuses octo # duplicate section
          cfg "[mcu octopus]" "serial: $byid/usb-Klipper_stm32f446xx_UNPLUGGED000-if00"
          refuses octo # path not present
          cfg "[mcu octopus]" "serial: $M"
          refuses octo # path is the Manta (H723), not an F446
          cfg "[mcu octopus]" "serial: $PWD/ttyACM1"
          refuses octo # raw tty, not a named Klipper F446 device
          ln -s "$PWD/ttyACM1" "$byid/usb-Klipper_stm32f446xx_ALIAS0000000-if00"
          cfg "[mcu]" "serial: $byid/usb-Klipper_stm32f446xx_ALIAS0000000-if00" "[mcu octopus]" "serial: $O"
          refuses octo # same device as [mcu], under another name

          # DFU device count: one board = several alt-setting lines.
          dfu() { printf 'Found DFU: [0483:df11] ver=0200, devnum=%s, cfg=1, intf=0, path="%s", alt=%s, name="@x", serial="PLACEHOLDER"\n' "$@"; }
          [ "$(printf 'nothing\n' | ${mcuSelect.stm32DfuCount})" = 0 ] || fail "dfu count 0"
          [ "$({ dfu 5 1-1 0; dfu 5 1-1 1; dfu 5 1-1 2; } | ${mcuSelect.stm32DfuCount})" = 1 ] || fail "dfu count 1"
          [ "$({ dfu 5 1-1 0; dfu 5 1-1 1; dfu 6 1-2 0; } | ${mcuSelect.stm32DfuCount})" = 2 ] || fail "dfu count 2"

          touch $out
        '';

        # bootstrap.sh's MCU serial detection (issue #51), run against a fake
        # /dev/serial/by-id and a temp printer.cfg.
        # The `switch` alias's health summary (issue #69), against fake
        # curl/systemctl/journalctl.
        # The detached switch body (issue #106), with fake store paths.
        tricca-switch = pkgs.runCommand "tricca-switch" { } ''
          ${pkgs.bash}/bin/bash ${./tests/tricca-switch.test.sh} ${./scripts/tricca-switch.sh}
          touch $out
        '';
        switch-health-check = pkgs.runCommand "switch-health-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
          ${pkgs.bash}/bin/bash ${./tests/switch-health-check.test.sh} ${./scripts/switch-health-check.sh}
          touch $out
        '';

        # The `webcam` helper (issue #81), against a fake /dev/v4l/by-id and
        # fake v4l2-ctl/systemctl/curl.
        webcam = pkgs.runCommand "webcam" { } ''
          ${pkgs.bash}/bin/bash ${./tests/webcam.test.sh} ${./scripts/webcam.sh}
          touch $out
        '';

        # The five schemas exist under the names .vscode/settings.json uses,
        # and are valid JSON.
        config-schemas = pkgs.runCommand "config-schemas" { nativeBuildInputs = [ pkgs.jq ]; } ''
          for name in gantry pipette liquid locations system; do
            jq -e '."$schema"' ${configSchemas}/$name.schema.json >/dev/null
          done
          touch $out
        '';

        # The `local-config` helper, against a local bare repo (no network).
        local-config = pkgs.runCommand "local-config" { nativeBuildInputs = [ pkgs.git ]; } ''
          ${pkgs.bash}/bin/bash ${./tests/local-config.test.sh} ${./scripts/local-config.sh}
          touch $out
        '';

        # `tap-branch`, against a local git repo and fake systemctl/curl.
        tap-branch =
          pkgs.runCommand "tap-branch"
            {
              nativeBuildInputs = [
                pkgs.git
                pkgs.jq
              ];
            }
            ''
              ${pkgs.bash}/bin/bash ${./tests/tap-branch.test.sh} ${./scripts/tap-branch.sh}
              touch $out
            '';

        # The kiosk's sudo rule for tap-branch parses (issue #129).
        tap-branch-sudoers = pkgs.runCommand "tap-branch-sudoers" { } ''
          ${pkgs.sudo}/bin/visudo -c -f ${./modules/tap-branch.sudoers}
          touch $out
        '';

        write-mcu-serials = pkgs.runCommand "write-mcu-serials" { } ''
          ${pkgs.bash}/bin/bash ${./tests/write-mcu-serials.test.sh} ${./scripts/write-mcu-serials.sh}
          touch $out
        '';
      };

      packages.${system} = {
        inherit tricca-autopipette mantaFirmware octopusFirmware;
        default = tricca-autopipette;
        # aarch64-linux-tricca-autopipette = (import nixpkgs { crossSystem = "aarch64-linux"; }).callPackage ./pkgs/tricca-autopipette.nix { src = tricca-src; };
      };
    };
}
