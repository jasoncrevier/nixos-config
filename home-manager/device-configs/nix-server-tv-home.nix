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

  # Crave has no Linux app, so the tile opens the site as a full-screen Chrome app
  # window. Chrome rather than Chromium because it ships Widevine for the DRM video
  # (software L3 on Linux, so expect about 720p). Its own profile keeps the Crave
  # sign-in separate. --start-fullscreen rather than --kiosk, which can't be exited.
  crave = pkgs.writeShellScriptBin "crave" ''
    exec ${pkgs.google-chrome}/bin/google-chrome-stable \
      --app=https://www.crave.ca/ \
      --start-fullscreen \
      --user-data-dir="$HOME/.local/share/crave-chrome" \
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

  # KWin script: close every app window, leaving the Bigscreen shell itself
  closeAppWindows = pkgs.writeText "tv-standby-close-windows.js" ''
    for (const w of workspace.windowList()) {
      if (w.normalWindow && w.resourceClass !== "plasmashell") {
        w.closeWindow();
      }
    }
  '';

  # The remote's Power button, like a Chromecast going to standby: stop whatever is
  # playing, back to the home screen, then cut the display signal so the TV does its
  # no-signal screensaver and auto-off. The PC keeps running; any button wakes it.
  tv-standby = pkgs.writeShellApplication {
    name = "tv-standby";
    runtimeInputs = with pkgs; [
      coreutils
      procps
      kdePackages.qttools # qdbus
      kdePackages.libkscreen # kscreen-doctor
    ];
    text = ''
      # Closing Big Picture's window only drops Steam back to its desktop window,
      # so shut Steam down properly (this also quits a running game)
      if pgrep -u "$USER" -x steam >/dev/null; then
        steam -shutdown || true
        for _ in $(seq 30); do
          pgrep -u "$USER" -x steam >/dev/null || break
          sleep 1
        done
      fi

      qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript tv-standby >/dev/null || true
      id=$(qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript ${closeAppWindows} tv-standby)
      qdbus org.kde.KWin "/Scripting/Script$id" org.kde.kwin.Script.run
      qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript tv-standby >/dev/null

      # Give apps a moment to close before the screen goes dark
      sleep 2
      kscreen-doctor --dpms off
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
  ];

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

    # The remote's Power button is remapped to Launch (1) (see nix-server-configuration.nix)
    hotkeys.commands.tv-standby = {
      name = "TV standby";
      key = "Launch (1)";
      command = "${tv-standby}/bin/tv-standby";
    };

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
