# Serves nix-server's store as a binary cache over Tailscale, and builds every host's
# system from GitHub main each night so the others download it instead of building.
# Once a week it also updates flake.lock, and pushes the new lock to main only if every
# host builds with it. The clients' side is binary-cache.nix, and update-notifier.nix tells
# the workstations when a new build for them is ready.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  repo = "jasoncrevier/nixos-config";
  stateDir = "/var/lib/fleet-prebuild";
  # Only the manifest is served; the out-links next to it stay private
  wwwDir = "${stateDir}/www";
  manifestPort = 5001;

  # fleet-build           build main as it is (nightly)
  # fleet-build --update  update flake.lock first, push it if everything builds (weekly)
  fleetBuild = pkgs.writeShellApplication {
    name = "fleet-build";
    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
      pkgs.git
      pkgs.jq
      pkgs.openssh
      pkgs.util-linux
    ];
    text = ''
      update=false
      [ "''${1:-}" = "--update" ] && update=true

      # The nightly and weekly jobs take turns instead of building side by side
      exec 9> "${stateDir}/.lock"
      flock 9

      work=$(mktemp -d)
      trap 'rm -rf "$work"' EXIT
      # Exit 75 (EX_TEMPFAIL) means "couldn't reach the network": fleet-update retries on it,
      # but not on a failed build, which would only fail again
      git clone --quiet --depth 1 "https://github.com/${repo}.git" "$work/repo" || exit 75
      cd "$work/repo"

      # The linux-plugins input is a folder in the workstations' Nextcloud, which nix-server
      # doesn't have: the update leaves it alone, and the plugins-update alias (fish.nix) copies
      # each locked version into the store here. The GC root keeps it from being collected.
      if $update; then
        echo "Updating flake.lock"
        mapfile -t inputs < <(jq -r '.nodes.root.inputs | keys[]' flake.lock | grep -vx linux-plugins)
        nix flake update "''${inputs[@]}" || exit 75
      fi

      plugins=$(nix-store --print-fixed-path --recursive sha256 \
        "$(jq -r '.nodes."linux-plugins".locked.narHash' flake.lock)" source)
      if ! nix-store --add-root "${stateDir}/linux-plugins" --realise "$plugins" > /dev/null; then
        echo "linux-plugins $plugins isn't in the store: run plugins-update on a workstation"
      fi

      # surface first: its kernel is compiled here (no cache has it) and needs ~30 GB of build
      # space. Built last, it found the disk full of the other hosts' new builds, which the GC
      # can't touch; built first, the GC can still clear the old builds to make room.
      hosts=$(nix eval --json .#nixosConfigurations --apply builtins.attrNames |
        jq -r 'sort_by(. != "surface") | .[]')

      # The disk can't hold every host's old and new builds at once, so let the GC take the
      # old ones as it needs room. If the update fails, the workstations miss the cache
      # until the nightly build of main puts them back.
      if $update; then
        for host in $hosts; do rm -f "${stateDir}/$host"; done
      fi

      failed=()
      for host in $hosts; do
        echo "Building $host"
        # --keep-going: one run shows every broken package, not just the first
        nix build --print-build-logs --keep-going \
          --out-link "${stateDir}/$host" \
          ".#nixosConfigurations.$host.config.system.build.toplevel" \
          || failed+=("$host")
      done

      if [ ''${#failed[@]} -gt 0 ]; then
        echo "Failed: ''${failed[*]}"
        if $update; then echo "flake.lock not pushed; main keeps its current lock"; fi
        exit 1
      fi

      if $update && ! git diff --quiet flake.lock; then
        git -c user.name="fleet-prebuild" -c user.email="fleet-prebuild@nix-server" \
          commit --quiet -m "flake.lock: update" flake.lock
        # Someone pushed to main while this ran: skip it, tonight's build picks up their commit
        if ! GIT_SSH_COMMAND="ssh -i ${config.sops.secrets.fleet_prebuild_deploy_key.path} -o IdentitiesOnly=yes" \
          git push --quiet "git@github.com:${repo}.git" HEAD:main; then
          echo "Push rejected (main moved); leaving the manifest as it was"
          exit 0
        fi
        echo "Pushed new flake.lock"
      fi

      # host -> store path of its build on main. Written only now, so a workstation is
      # never told about a build that isn't on main or isn't in the cache.
      rev=$(git rev-parse HEAD)
      for host in $hosts; do
        jq -n --arg h "$host" --arg p "$(readlink "${stateDir}/$host")" '{($h): $p}'
      done | jq -s --arg rev "$rev" '{rev: $rev, hosts: add}' > "${wwwDir}/manifest.json.tmp"
      mv "${wwwDir}/manifest.json.tmp" "${wwwDir}/manifest.json"
    '';
  };

  fleetService = description: args: {
    inherit description;
    serviceConfig = {
      Type = "oneshot";
      User = "fleet-prebuild";
      Group = "fleet-prebuild";
      WorkingDirectory = stateDir;
      ExecStart = "${fleetBuild}/bin/fleet-build ${args}";
      # Stay out of the way of the game servers and the TV
      Nice = 19;
      IOSchedulingClass = "idle";
    };
  };
in
{
  # Both kept in server-secrets.yaml, which only nix-server can decrypt: either one is enough
  # to push changes onto every machine in the fleet.

  # Created with `nix key generate-secret --key-name nix-server-2`; the public half is in binary-cache.nix
  sops.secrets.harmonia_signing_key = {
    sopsFile = ../server-secrets.yaml;
    # Harmonia reads the key only at startup
    restartUnits = [ "harmonia.service" ];
  };

  # Write-access deploy key for the repo, so the weekly job can push flake.lock
  sops.secrets.fleet_prebuild_deploy_key = {
    sopsFile = ../server-secrets.yaml;
    owner = "fleet-prebuild";
  };

  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ config.sops.secrets.harmonia_signing_key.path ];
  };

  # The manifest that the workstations' update-notifier.nix polls
  services.static-web-server = {
    enable = true;
    listen = "[::]:${toString manifestPort}";
    root = wwwDir;
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    5000
    manifestPort
  ];

  # Garbage-collect during builds instead of failing when the disk fills up: starts below
  # 30 GB free and stops once 60 GB is free. A lock update holds every host's old and new
  # builds at once and downloads in bursts, which overran the old 10 GB margin.
  nix.settings = {
    min-free = 30 * 1024 * 1024 * 1024;
    max-free = 60 * 1024 * 1024 * 1024;
    # Big NARs kept failing mid-stream with "Stream error in the HTTP/2 framing layer"
    # (2026-12-20). cache.nixos.org recovers by resuming, but cache.nixos-cuda.org's
    # multi-GB CUDA libraries can't resume, so one dropped stream failed the whole update.
    http2 = false;
    # Build from source when a cache can't deliver a path instead of failing the host: on
    # 2026-12-27 a 15 s connect timeout to cache.nixos-cuda.org failed grunt's whole build.
    fallback = true;
    # A fetched source has no derivation to fall back on, so it has to download. Overnight
    # 2026-12-27 both caches had bursts of 15 s connect timeouts and one such source failed
    # after Nix's 5 tries; be more patient than the defaults (15 s, 5 attempts).
    connect-timeout = 60;
    download-attempts = 10;
  };

  # The builds run in nix-daemon, not in fleet-update's unit, so its Nice/IOSchedulingClass
  # never reached them. Compiling Inkscape on 2026-12-28 stalled the Minecraft server for 60 s
  # and its watchdog crashed it; at idle priority the builds only use what's left over.
  nix.daemonCPUSchedPolicy = "idle";
  nix.daemonIOSchedClass = "idle";

  # Each of nix-server's own generations pins a ~35-42 GB closure (CUDA for Ollama, Immich and
  # abogen); keep fewer than base.nix does, and clean daily: a busy week of deploys left 14
  # generations pinned, and the Sunday lock update then ran the disk to 0 bytes (2026-12-20).
  programs.nh.clean = {
    dates = lib.mkForce "daily";
    extraArgs = lib.mkForce "--keep 3 --keep-since 2d";
  };

  # Its out-links in /var/lib/fleet-prebuild are GC roots, so the latest builds survive nh clean
  users.users.fleet-prebuild = {
    isSystemUser = true;
    group = "fleet-prebuild";
    home = stateDir;
    createHome = true;
    # static-web-server runs as its own user and needs to reach www/
    homeMode = "755";
  };
  users.groups.fleet-prebuild = { };

  systemd.tmpfiles.rules = [ "d ${wwwDir} 0755 fleet-prebuild fleet-prebuild -" ];

  # So the push doesn't stop at an unknown-host prompt
  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  systemd.services = {
    # By hand after pushing a change: sudo systemctl start --no-block fleet-prebuild
    fleet-prebuild = fleetService "Build every host's system for the binary cache" "" // {
      startAt = "04:00";
    };

    # By hand: the upgrade alias. Sunday 05:00: the home connection has dropped around 02:00
    # on Sunday nights, and this is clear of restic (03:00); the 04:00 prebuild holds the
    # lock until it's done, so the two still take turns.
    fleet-update = lib.mkMerge [
      (fleetService "Update flake.lock, and push it if every host builds" "--update")
      {
        startAt = "Sun 05:00";
        # Try again in 30 minutes if GitHub or the inputs were unreachable (exit 75), three tries
        # in all; a failed build doesn't retry. The ntfy alert only goes out once it gives up.
        serviceConfig = {
          RestartForceExitStatus = 75;
          RestartSec = "30min";
        };
        startLimitIntervalSec = 2 * 60 * 60;
        startLimitBurst = 3;
      }
    ];
  };

  # Catch up after boot if nix-server was off at the scheduled time
  systemd.timers.fleet-prebuild.timerConfig.Persistent = true;
  systemd.timers.fleet-update.timerConfig.Persistent = true;

  # ntfy alert when a build fails (see failure-alerts.nix)
  failureAlerts.services = [
    "fleet-prebuild"
    "fleet-update"
  ];
}
