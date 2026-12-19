# The unprivileged user nix-server logs into on the TV (see nix-server-configuration.nix).

{
  lib,
  pkgs,
  ...
}:

let
  steam-bigpicture = pkgs.makeDesktopItem {
    name = "steam-bigpicture";
    desktopName = "Steam Big Picture";
    # -pipewire: on Wayland, Remote Play otherwise falls back to X11 capture and input
    exec = "steam -gamepadui -pipewire";
    icon = "steam";
    # Puts it in Bigscreen's Games row
    categories = [ "Game" ];
  };

  # Crave has no Linux app, so the tile opens Crave's connected-TV web app (the 10-foot
  # UI its Xbox app loads in a WebView2; found via that app's initialUri) as a
  # full-screen Chrome app window. Crave builds it once per platform host. The Fire TV
  # build takes Esc as Back (what the remote's Back is mapped to) and falls back
  # cleanly without its native bridge; the LG build only knows webOS's Back key, and
  # the Xbox and Samsung builds lean on their own platform APIs. The user agent is
  # Chrome's own plus " WPE": the Jasper player only builds its TV controls (and their
  # d-pad handling) when the UA names a TV platform, and with a desktop UA the overlay
  # never mounts, so arrows/OK do nothing during playback. WPE (Comcast's TV browser)
  # picks a stream profile that still plays with Chrome's Widevine; Kepler (Fire TV
  # Vega) picks one that fails with [3001/6001], a DRM system Chrome lacks (both tested
  # 2026-12-17; the other markers are Xbox, PS5, webOS, Tizen). Chrome rather than
  # Chromium because it ships Widevine (software L3 on Linux, so expect about 720p). Its own
  # profile keeps the Crave sign-in separate. --start-fullscreen rather than --kiosk,
  # which can't be exited.
  # The player reads keydown keyCodes (Play/Pause 179, RW/FF 227/228, PgUp/PgDn skip;
  # arrows/OK drive the on-screen controls). Plasma's global Media Play shortcut takes
  # the remote's Play/Pause, so Crave is controlled with d-pad/OK on purpose (2026-12-17).
  crave = pkgs.writeShellScriptBin "crave" ''
    exec ${pkgs.google-chrome}/bin/google-chrome-stable \
      --app=https://crave.firetv.bellmedia.ca/ \
      --user-agent="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${lib.versions.major pkgs.google-chrome.version}.0.0.0 Safari/537.36 WPE" \
      --start-fullscreen \
      --user-data-dir="$HOME/.local/share/crave-tv-chrome" \
      --no-first-run \
      --no-default-browser-check \
      --password-store=basic \
      --class=crave \
      "$@"
  '';

  crave-tile = pkgs.makeDesktopItem {
    name = "crave";
    desktopName = "Crave";
    exec = "${crave}/bin/crave";
    icon = "video-television";
    # Puts it in Bigscreen's video row, next to Jellyfin
    categories = [
      "AudioVideo"
      "Video"
      "TV"
    ];
    startupWMClass = "crave";
  };

  # Prime Video has no TV web UI (its living-room apps run on Amazon's own native
  # runtime), so the tile opens the desktop site the same way as Crave, browsed with
  # the air mouse. No user-agent override. Linux browsers only get SD (~480p) from
  # Prime because Chrome's Widevine is software L3 here.
  primevideo = pkgs.writeShellScriptBin "primevideo" ''
    exec ${pkgs.google-chrome}/bin/google-chrome-stable \
      --app=https://www.primevideo.com/ \
      --start-fullscreen \
      --user-data-dir="$HOME/.local/share/primevideo-tv-chrome" \
      --no-first-run \
      --no-default-browser-check \
      --password-store=basic \
      --class=primevideo \
      "$@"
  '';

  primevideo-tile = pkgs.makeDesktopItem {
    name = "primevideo";
    desktopName = "Prime Video";
    exec = "${primevideo}/bin/primevideo";
    icon = "video-television";
    # Bigscreen's video row, next to Crave
    categories = [
      "AudioVideo"
      "Video"
      "TV"
    ];
    startupWMClass = "primevideo";
  };

  # KWin script: close every app window, leaving the Bigscreen shell itself
  closeAppWindows = pkgs.writeText "tv-standby-close-windows.js" ''
    for (const w of workspace.windowList()) {
      if (w.normalWindow && w.resourceClass !== "plasmashell") {
        w.closeWindow();
      }
    }
  '';

  # Close every app like a Chromecast going to standby: shut Steam down properly, then
  # close every app window, leaving the Bigscreen home screen. Used by tv-remote (Power,
  # or the TV turning off) and by a long press of the Chromecast remote's Input button
  # (ccremote-input). Runs one at a time: a second caller waits, then finds little to do.
  tv-close-apps = pkgs.writeShellApplication {
    name = "tv-close-apps";
    runtimeInputs = with pkgs; [
      coreutils
      procps
      util-linux # flock
      kdePackages.qttools # qdbus
    ];
    text = ''
      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/tv-close-apps.lock"
      flock 9

      # Closing Big Picture's window only drops Steam back to its desktop window,
      # so shut Steam down properly (this also quits a running game)
      if pgrep -u "$USER" -x steam >/dev/null; then
        steam -shutdown || true
        for _ in $(seq 30); do
          pgrep -u "$USER" -x steam >/dev/null || break
          sleep 1
        done
      fi

      qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript tv-close-apps >/dev/null || true
      id=$(qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript ${closeAppWindows} tv-close-apps)
      qdbus org.kde.KWin "/Scripting/Script$id" org.kde.kwin.Script.run
      qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript tv-close-apps >/dev/null
    '';
  };

  # Remote app buttons: bring the app's window to the front if it's running, otherwise
  # start it. `process` is matched against command lines (pgrep -f), `window` against
  # the lower-cased window class/app id.
  mkTvOpen =
    {
      name,
      process,
      window,
      command,
    }:
    let
      focus = pkgs.writeText "tv-open-${name}.js" ''
        for (const w of workspace.windowList()) {
          const id = [w.resourceClass, w.resourceName, w.desktopFileName].join(" ").toLowerCase();
          if (w.normalWindow && id.includes("${window}")) {
            w.minimized = false;
            workspace.activeWindow = w;
            break;
          }
        }
      '';
    in
    pkgs.writeShellApplication {
      name = "tv-open-${name}";
      runtimeInputs = with pkgs; [
        procps
        util-linux # setsid
        kdePackages.qttools # qdbus
      ];
      text = ''
        if ! pgrep -u "$USER" -f ${lib.escapeShellArg process} >/dev/null; then
          setsid -f ${command} >/dev/null 2>&1
          exit 0
        fi
        qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript tv-open >/dev/null || true
        id=$(qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript ${focus} tv-open)
        qdbus org.kde.KWin "/Scripting/Script$id" org.kde.kwin.Script.run
        qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript tv-open >/dev/null
      '';
    };

  # The script names don't contain the pgrep patterns, so pgrep can't match itself
  tv-open-youtube = mkTvOpen {
    name = "youtube";
    process = "VacuumTube";
    window = "vacuumtube";
    command = "${pkgs.vacuum-tube}/bin/VacuumTube";
  };
  # Same flags as the Jellyfin tile below
  tv-open-jellyfin = mkTvOpen {
    name = "jellyfin";
    process = "jellyfin-desktop";
    window = "jellyfin";
    command = "${pkgs.jellyfin-desktop}/bin/jellyfin-desktop --fullscreen --tv --platform xcb";
  };

  # Makes the Chromecast remote's mic button send a key: it only does once the host
  # announces Android TV Voice v1.0 (see scripts/ccremote-mic.py)
  ccremote-mic = pkgs.writers.writePython3Bin "ccremote-mic" {
    libraries = with pkgs.python3Packages; [
      bleak
      dbus-fast
    ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../../scripts/ccremote-mic.py);

  # Long-press Input to close every app (see scripts/ccremote-input.py)
  ccremote-input = pkgs.writers.writePython3Bin "ccremote-input" {
    libraries = [ pkgs.python3Packages.evdev ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../../scripts/ccremote-input.py);

  # Both remotes' Power and Vol+/Vol-/Mute drive the TV over RS-232, and the TV turning
  # off by itself closes every app (see scripts/tv-remote.py)
  tv-remote = pkgs.writers.writePython3Bin "tv-remote" {
    libraries = [ pkgs.python3Packages.evdev ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../../scripts/tv-remote.py);
in

{
  imports = [
    ../games.nix
    ../plasma.nix
    ../theme.nix
  ];

  # The session is Plasma Bigscreen, so its home screen is the launcher and
  # Big Picture is one tile on it rather than autostarting over the top
  home.packages = [
    steam-bigpicture
    pkgs.jellyfin-desktop
    pkgs.vacuum-tube
    crave-tile
    primevideo-tile
  ];

  # Mic button -> task overview: ccremote-mic gets the remote to send AC Search for
  # the mic, which the hwdb maps to Compose (nix-server-configuration.nix)
  systemd.user.services.ccremote-mic = {
    Unit = {
      Description = "Chromecast remote mic button -> task overview";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${ccremote-mic}/bin/ccremote-mic";
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Input button: a long press closes every app, leaving the TV on. Reads the remote's
  # event node, which a udev rule in nix-server-configuration.nix opens to tv.
  systemd.user.services.ccremote-input = {
    Unit = {
      Description = "Chromecast remote Input button long press -> close all apps";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${ccremote-input}/bin/ccremote-input --command ${tv-close-apps}/bin/tv-close-apps";
      # tv-close-apps needs steam (programs.steam, in the system profile)
      Environment = [ "PATH=/etc/profiles/per-user/tv/bin:/run/current-system/sw/bin" ];
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Power on either remote turns the TV on, or off and closes every app; Vol+/Vol-/Mute
  # set the TV's own volume, and Plasma's output stays at 100%. The TV turning off any
  # other way also closes every app. Talks to the TV over RS-232 (/dev/lg-tv, through
  # tv's dialout group) and reads both remotes (udev rules in nix-server-configuration.nix).
  systemd.user.services.tv-remote = {
    Unit = {
      Description = "TV remotes -> LG TV power and volume over RS-232";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${tv-remote}/bin/tv-remote --close-command ${tv-close-apps}/bin/tv-close-apps";
      # tv-close-apps needs steam (programs.steam, in the system profile); wpctl
      Environment = [ "PATH=/etc/profiles/per-user/tv/bin:/run/current-system/sw/bin" ];
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Shadows the package's own launcher, which opens the mouse-driven desktop UI,
  # so the one Jellyfin tile opens the remote-friendly TV UI full screen.
  # --platform xcb runs it under XWayland: on Wayland with the NVIDIA driver its
  # embedded mpv video shows as a blank white frame while the audio plays.
  xdg.desktopEntries."org.jellyfin.JellyfinDesktop" = {
    name = "Jellyfin";
    exec = "jellyfin-desktop --fullscreen --tv --platform xcb";
    icon = "org.jellyfin.JellyfinDesktop";
    categories = [
      "AudioVideo"
      "Video"
      "Player"
      "TV"
    ];
    settings.StartupWMClass = "org.jellyfin.JellyfinDesktop";
  };

  programs.plasma = {
    kscreenlocker.lockOnResume = false;

    # The Chromecast remote's YouTube and Netflix buttons (see nix-server-configuration.nix)
    hotkeys.commands.tv-youtube = {
      name = "Open YouTube (VacuumTube)";
      key = "Launch (2)";
      command = "${tv-open-youtube}/bin/tv-open-youtube";
    };
    hotkeys.commands.tv-jellyfin = {
      name = "Open Jellyfin";
      key = "Launch (3)";
      command = "${tv-open-jellyfin}/bin/tv-open-jellyfin";
    };

    configFile = {
      kwinrc.Xwayland.Scale = 1.35;
      kcminputrc."Libinput/13364/53311/Keychron M6 Mouse".NaturalScroll = true;
    };
  };
}
