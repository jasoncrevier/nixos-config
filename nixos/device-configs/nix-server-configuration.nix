# Configuration for my home server

{ pkgs, ... }:

let
  # The remote's Menu key is bound to "Toggle Bigscreen Tasks Overview", but the
  # home screen never handled that shortcut, so the key did nothing
  plasma-bigscreen = pkgs.kdePackages.plasma-bigscreen.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../../misc/plasma-bigscreen-tasks-shortcut.patch ];
  });
in

{
  imports = [
    ./nix-server-hardware-configuration.nix
    (import ../media-mount.nix { })

    ../abogen.nix
    ../ai.nix
    ../backup-watch.nix
    ../binary-cache-server.nix
    ../desktop.nix
    ../failure-alerts.nix
    ../homelab-mcp.nix
    ../immich.nix
    ../jellyfin.nix
    ../karakeep.nix
    ../minecraft.nix
    ../nextcloud-mcp.nix
    ../nvidia.nix
    ../plasma.nix
    ../project-zomboid.nix
    ../sops.nix
    ../ssh.nix
    ../steam.nix
    ../sunshine.nix
    ../systemd-boot.nix
    ../tailscale.nix
    ../tv-quota.nix
    ../valheim.nix
    ../wyoming.nix

    ../../scripts/listenbrainz-export.nix
    ../../scripts/pi-config-pull.nix
    ../../scripts/bitwarden-backup-reminder.nix
  ];

  # The TV logs in as tv, which has no sudo. dialout opens the TV's RS-232 port
  # (/dev/lg-tv) to tv-remote (see nix-server-tv-home.nix)
  users.users.tv = {
    isNormalUser = true;
    description = "TV";
    extraGroups = [ "dialout" ];
  };

  home-manager.users.tv = ../../home-manager/device-configs/nix-server-tv-home.nix;

  services.displayManager.autoLogin = {
    enable = true;
    user = "tv";
  };

  # Sunshine streams the TV session, so start it with tv's desktop
  services.sunshine.autoStart = true;

  # Disable Wayland for SDDM. Relogin puts tv straight back into Bigscreen after a logout
  services = {
    displayManager.sddm.wayland.enable = false;
    displayManager.sddm.autoLogin.relogin = true;
  };

  # tv autologins into Plasma Bigscreen, the TV-style Plasma shell
  services.displayManager = {
    sessionPackages = [ plasma-bigscreen ];
    defaultSession = "plasma-bigscreen-wayland";
  };
  environment.systemPackages = [
    plasma-bigscreen
    # Programs the Chromecast remote's TV IR button. It holds only one IR key;
    # `ccremote-ir lg` puts Power on IR (`--only volup` etc. for another key), and
    # `ccremote-ir reset` clears it. Kept clear (since 2026-12-18): Power goes to
    # nix-server over Bluetooth and on to the TV over RS-232 (see the hwdb block below)
    (pkgs.writers.writePython3Bin "ccremote-ir" {
      libraries = [ pkgs.python3Packages.bleak ];
      flakeIgnore = [ "E501" ];
    } (builtins.readFile ../../scripts/ccremote-ir.py))
    # The LG TV over RS-232: `lg-tv status`, `on`, `off`, `vol-up`... (see pkgs/lg-tv.nix)
    (pkgs.callPackage ../../pkgs/lg-tv.nix { })
  ];

  # Bigscreen's input handler (remote, gamepad and CEC navigation) injects keys through
  # /dev/uinput; the package's udev rule (services.udev.packages below) gives the
  # logged-in user access to it
  hardware.uinput.enable = true;

  # AXGear MS-AIR-DM air mouse (its dongle shows up as "XING WEI 2.4G", 1915:1025).
  # Most buttons already match Bigscreen: OK is Enter, Home is Home Page (home screen),
  # Menu is the Menu key (task overview). Fixes for the rest:
  # - Back sends KEY_BACK, which most apps ignore, so make it Esc
  # - Power (System Control 0x10081) would shut down the server, so it becomes F17,
  #   and Vol+/Vol-/Mute become F14/F15/F16: tv-remote (tv's session, see
  #   nix-server-tv-home.nix) turns those into TV power and volume over RS-232.
  #   Nothing else binds F14-F17 (xkb's Launch5-8), so Plasma's volume stays put.
  # - Sleep would suspend the server, so it does nothing
  # The Chromecast remote below has its own block.
  # hwdb is only applied when a device appears: after changing this, replug the
  # receiver, reconnect the remote, or run
  # `sudo udevadm trigger --subsystem-match=input --action=change`
  services.udev.extraHwdb = ''
    evdev:input:b0003v1915p1025*
     KEYBOARD_KEY_c0224=esc
     KEYBOARD_KEY_10081=f17
     KEYBOARD_KEY_c00e9=f14
     KEYBOARD_KEY_c00ea=f15
     KEYBOARD_KEY_c00e2=f16
     KEYBOARD_KEY_10082=reserved
     KEYBOARD_KEY_c0032=reserved

    # Chromecast (Google TV) voice remote over Bluetooth ("Chromecast Remote", 18d1:9450).
    # Every button is one Consumer Control usage. Its IR key is kept clear
    # (`ccremote-ir reset`), so Power, Volume and Mute all arrive over Bluetooth.
    # - Power (AL Terminal Lock, which would lock the session) and Vol+/Vol-/Mute: F17
    #   and F14/F15/F16, like the air mouse, for tv-remote (TV power and volume over
    #   RS-232)
    # - Input (Media Select TV): KEY_PROG4, which nothing binds; ccremote-input (tv's
    #   session) watches it and closes every app on a long press
    # - OK (Menu Pick) sends KEY_SELECT, which apps ignore: Enter
    # - Back (AC Back): Esc, like the air mouse
    # - Assistant (AC Search): Compose, the key the air mouse's Menu sends (Qt "Menu",
    #   bound to the task overview). The mic only sends AC Search once the host has
    #   announced Android TV Voice v1.0: ccremote-mic (tv's session, see
    #   nix-server-tv-home.nix) does that on every connection
    # - YouTube (0x77) and Netflix (0x78): Launch (2) and (3), see nix-server-tv-home.nix
    # - Home (AC Home), the d-pad and Play/Pause work as they are
    evdev:input:b0005v18D1p9450*
     KEYBOARD_KEY_c0041=enter
     KEYBOARD_KEY_c0224=esc
     KEYBOARD_KEY_c0221=compose
     KEYBOARD_KEY_c0077=prog2
     KEYBOARD_KEY_c0078=prog3
     KEYBOARD_KEY_c019e=f17
     KEYBOARD_KEY_c00e2=f16
     KEYBOARD_KEY_c00e9=f14
     KEYBOARD_KEY_c00ea=f15
     KEYBOARD_KEY_c0089=prog4
  '';
  # Seat user (tv) gets read access to the remotes' event nodes, for ccremote-input
  # (Chromecast remote) and tv-remote (both), and to Logitech Bluetooth keyboards and
  # mice, for monitor-input (home-manager/monitor-game.nix). uaccess has to be tagged before
  # 73-seat-late.rules applies it, and extraRules lands in 99-local.rules, too late:
  # hence a 70- rules file
  services.udev.packages = [
    plasma-bigscreen
    (pkgs.writeTextFile {
      name = "ccremote-udev-rules";
      destination = "/etc/udev/rules.d/70-ccremote.rules";
      text = ''
        SUBSYSTEM=="input", KERNEL=="event*", ATTRS{id/bustype}=="0005", ATTRS{id/vendor}=="18d1", ATTRS{id/product}=="9450", TAG+="uaccess"
        SUBSYSTEM=="input", KERNEL=="event*", ATTRS{idVendor}=="1915", ATTRS{idProduct}=="1025", TAG+="uaccess"
        SUBSYSTEM=="input", KERNEL=="event*", ATTRS{id/bustype}=="0005", ATTRS{id/vendor}=="046d", TAG+="uaccess"
      '';
    })
    # The TV's RS-232 adapter (FTDI FT232R -> null modem -> the TV's RS-232C port) as
    # /dev/lg-tv, and ModemManager leaves it alone instead of probing it on every plug-in.
    # ID_MM_DEVICE_IGNORE has to be set before ModemManager's own 77- rules read it.
    (pkgs.writeTextFile {
      name = "lg-tv-udev-rules";
      destination = "/etc/udev/rules.d/70-lg-tv.rules";
      text = ''
        SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="A9JQJP5R", SYMLINK+="lg-tv", ENV{ID_MM_DEVICE_IGNORE}="1"
      '';
    })
  ];
  # Belt and braces: logind ignores power/sleep keys from the remotes even if they
  # send them under some other scancode
  services.udev.extraRules = ''
    SUBSYSTEM=="input", KERNEL=="event*", ATTRS{idVendor}=="1915", ATTRS{idProduct}=="1025", TAG-="power-switch"
    SUBSYSTEM=="input", KERNEL=="event*", ATTRS{id/bustype}=="0005", ATTRS{id/vendor}=="18d1", ATTRS{id/product}=="9450", TAG-="power-switch"
  '';

  # Remote builds for the machines that offload here (see remote-builder.nix). These keys
  # log in as nix-ssh, which can only run nix-daemon: no shell, no forwarding.
  # trusted is needed so clients can upload their unsigned build inputs.
  nix.sshServe = {
    enable = true;
    protocol = "ssh-ng";
    write = true;
    trusted = true;
    # Root's remote-build keys on the clients
    keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEZkNWP4k2SUAFTXadWUnx0Fpu4HQ0EAzwEbDv7+m5UT nix-builder@thinkpad"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMbZZ85vml0wCwXZf90pUL6sBypIbVJRtvo5etn5bwjo nix-builder@grunt"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL6EfMXZgZbss6Vld8Jjy77xaHDswiXplMjFttjmQxcV nix-builder@surface"
    ];
  };

  # Nightly restic backup to B2 of what the service modules list (see backups.nix)
  backups = {
    enable = true;
    sopsFile = ../../server-secrets.yaml;
    heartbeat = true; # needs restic_heartbeat_url in the sops file
  };

  # ntfy alert when any of these fail (see failure-alerts.nix)
  failureAlerts.services = [
    "homelab-mcp"
    "jellyfin"
    "karakeep-web"
    "karakeep-workers"
    "listenbrainz-export"
    "minecraft-server"
    "ollama"
    "open-webui"
    "pi-config-pull"
    "bitwarden-backup-reminder"
    "podman-nextcloud-mcp"
    "podman-project-zomboid"
    "steam@"
    "valheim"
    "wyoming-faster-whisper-knight"
    "wyoming-piper-knight"
  ];

  # Jellyfin's metadata (~14 GB of artwork, fetched again on a rescan) lives on the HDD:
  # the root SSD needs the room for the weekly flake.lock update's builds
  fileSystems."/var/lib/jellyfin/metadata" = {
    device = "/mnt/Main_storage/jellyfin-metadata";
    fsType = "none";
    options = [
      "bind"
      "nofail"
      "x-systemd.requires-mounts-for=/mnt/Main_storage"
    ];
  };
  systemd.services.jellyfin.unitConfig.RequiresMountsFor = [ "/var/lib/jellyfin/metadata" ];

  #~Hostname~
  networking.hostName = "nix-server";

  # The NixOS release this machine was first installed with. Don't change it
  # without reading the release notes: it controls how existing state is handled.
  system.stateVersion = "23.05";
}
