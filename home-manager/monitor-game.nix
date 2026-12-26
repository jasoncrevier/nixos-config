# Play a Steam game on nix-server's DisplayPort monitor while the TV (HDMI) carries on.
#
# Both screens hang off one GPU, so the monitor can't have a login session of its own.
# Instead Steam runs in a gamescope window that fills the monitor, inside the TV's
# Plasma session but cut off from it:
# - The monitor is only switched on while monitor-game runs, so the rest of the time
#   the TV is Plasma's one screen
# - The window never takes the keyboard focus and can't be minimized or closed
#   (window-rules below), so both remotes keep driving the TV, and the Home button and
#   tv-close-apps leave the game alone
# - monitor-input takes the Bluetooth keyboard and mouse away from Plasma and hands
#   them straight to gamescope (see scripts/monitor-input.py)
# - Steam reads the Steam Controller itself. Bigscreen stops listening to controllers
#   meanwhile, and Jellyfin and VacuumTube never do (nix-server-tv-home.nix)
# - Game sound goes to the monitor, everything else stays on the TV
#
# Start: Ctrl+Alt+G on the Bluetooth keyboard, or the "Steam on the monitor" tile.
# Stop: Switch to Desktop in Steam's power menu, or Ctrl+Alt+Backspace. Not Shut Down:
# that one is for the whole of nix-server.
# Mouse speed: Ctrl+Alt+= and Ctrl+Alt+- while it runs, Ctrl+Alt+0 resets it (Plasma's
# mouse settings don't reach it).
# Steam runs once per user, so starting this closes a Steam that's open on the TV.

{ lib, pkgs, ... }:

let
  monitor = "DP-1";
  tv = "HDMI-A-1";
  tvAudioName = "LG TV"; # what the TV calls itself over HDMI (pactl list cards)
  sink = "monitor-game";

  monitor-input = pkgs.writers.writePython3Bin "monitor-input" {
    libraries = [ pkgs.python3Packages.evdev ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../scripts/monitor-input.py);

  # KWin script: keep gamescope on the monitor. A window rule can't: for Wayland
  # windows KWin only applies its screen setting when the window is moved.
  place = pkgs.writeText "monitor-game-place.js" ''
    function place(w) {
      if (w.resourceClass !== "gamescope") return;
      const output = workspace.screens.find((o) => o.name === "${monitor}");
      if (output && w.output !== output) workspace.sendClientToScreen(w, output);
    }
    workspace.windowAdded.connect(place);
    workspace.screensChanged.connect(() => workspace.windowList().forEach(place));
    workspace.windowList().forEach(place);
  '';

  # Prints "<card> <active profile> <N> <name>" for every HDMI/DP screen that takes
  # sound on the NVIDIA card. N is the card's Nth HDMI output; which screen gets which N
  # depends on the order they were plugged in, so go by the screen's name.
  hdmiAudio = ''
    hdmi_audio() {
      pactl -f json list cards | jq -r '
        .[] | select(.properties["alsa.id"] == "NVidia") | . as $card | .ports | to_entries[]
        | select(.key | startswith("hdmi-output-"))
        | select(.value.availability == "available")
        | [$card.name, $card.active_profile, (.key | ltrimstr("hdmi-output-")),
           .value.properties["device.product.name"] // "?"] | join(" ")'
    }
  '';

  # Whether Bigscreen turns controller buttons into keys for the TV. It remembers this
  # across restarts, so tv-only also turns it back on.
  tvControllers = on: ''
    qdbus org.kde.plasma.bigscreen.inputhandler /InputHandler \
      org.kde.plasma.bigscreen.inputhandler.gameControllerEnabled ${lib.boolToString on} || true
  '';

  # At login: monitor off, and the TV's sound really on the TV. With two screens on the
  # card, PipeWire would otherwise pick whichever HDMI output comes first.
  tv-only = pkgs.writeShellApplication {
    name = "tv-only";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      kdePackages.libkscreen # kscreen-doctor
      kdePackages.qttools # qdbus
      pulseaudio # pactl
    ];
    text = ''
      ${hdmiAudio}
      if grep -qx connected /sys/class/drm/card*-${monitor}/status; then
        kscreen-doctor output.${tv}.enable output.${tv}.priority.1 output.${monitor}.disable || true
      fi
      for _ in $(seq 10); do
        qdbus org.kde.plasma.bigscreen.inputhandler >/dev/null 2>&1 && break
        sleep 1
      done
      ${tvControllers true}

      for _ in $(seq 10); do
        while read -r card active n name; do
          [ "$name" = "${tvAudioName}" ] || continue
          profile=output:hdmi-stereo
          [ "$n" = 0 ] || profile+="-extra$n"
          if [ "$active" != "$profile" ]; then
            echo "TV sound: $active -> $profile"
            pactl set-card-profile "$card" "$profile"
            sleep 1
            # The TV's own volume is the one that moves (see tv-remote)
            pactl set-sink-volume @DEFAULT_SINK@ 100%
          fi
          exit 0
        done < <(hdmi_audio)
        sleep 2
      done
      echo "no HDMI sound output called ${tvAudioName}"
    '';
  };

  # What Steam runs for Switch to Desktop, its only way out inside gamescope (it hides
  # Exit Steam there). SteamOS has this command; without it Steam hangs.
  switch-to-desktop = pkgs.writeShellScriptBin "steamos-session-select" ''
    exec ${pkgs.systemd}/bin/systemctl --user --no-block stop monitor-game
  '';

  # Runs inside gamescope, which sets LIBEI_SOCKET to its input socket
  inside = pkgs.writeShellScript "monitor-game-inside" ''
    ${monitor-input}/bin/monitor-input \
      --libei ${lib.getLib pkgs.libei}/lib/libei.so.1 \
      --socket "$LIBEI_SOCKET" \
      --device 0005:046d \
      --device "*:28de" \
      --speed-file "''${XDG_STATE_HOME:-$HOME/.local/state}/monitor-game/mouse-speed" \
      --stop-command "systemctl --user stop monitor-game" &
    export PATH=${switch-to-desktop}/bin:$PATH
    exec steam -gamepadui
  '';

  start = pkgs.writeShellApplication {
    name = "monitor-game-start";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      kdePackages.kde-cli-tools # kde-inhibit
      kdePackages.libkscreen
      kdePackages.qttools # qdbus
      libnotify
      procps
      pulseaudio
    ];
    text = ''
      ${hdmiAudio}
      if ! grep -qx connected /sys/class/drm/card*-${monitor}/status; then
        notify-send "Steam on the monitor" "The monitor is off or unplugged" || true
        exit 1
      fi

      if pgrep -u "$USER" -x steam >/dev/null; then
        steam -shutdown || true
        for _ in $(seq 30); do
          pgrep -u "$USER" -x steam >/dev/null || break
          sleep 1
        done
      fi

      ${tvControllers false}
      kscreen-doctor output.${tv}.priority.1 output.${monitor}.enable output.${monitor}.priority.2
      for _ in $(seq 20); do
        grep -qx enabled /sys/class/drm/card*-${monitor}/enabled && break
        sleep 0.5
      done

      # A second sound output next to the TV's, on the monitor's HDMI/DP channel. The
      # card's own profiles only allow one at a time.
      for _ in $(seq 5); do
        n=$(hdmi_audio | while read -r _ _ n name; do [ "$name" = "${tvAudioName}" ] || echo "$n"; done | head -n1) || true
        [ -n "$n" ] && break
        sleep 1
      done
      if [ -n "$n" ] && pactl load-module module-alsa-sink "device=hdmi:CARD=NVidia,DEV=$n" \
        sink_name=${sink} "sink_properties='node.description=\"Game monitor\" priority.session=1'"; then
        export PULSE_SINK=${sink} PIPEWIRE_NODE=${sink}
      else
        echo "no sound on the monitor; the game will use the TV's"
      fi

      id=$(qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript ${place} monitor-game)
      qdbus org.kde.KWin "/Scripting/Script$id" org.kde.kwin.Script.run

      # kde-inhibit: Plasma doesn't see the keyboard and mouse, so without it the
      # screens would go to sleep mid-game. --force-grab-cursor: gamescope draws the
      # pointer itself.
      exec kde-inhibit --power --screenSaver \
        ${lib.getExe pkgs.gamescope} --backend wayland -f -W 1920 -H 1080 \
        --steam --force-grab-cursor -- ${inside}
    '';
  };

  cleanup = pkgs.writeShellApplication {
    name = "monitor-game-cleanup";
    runtimeInputs = with pkgs; [
      gawk
      kdePackages.libkscreen
      kdePackages.qttools
      pulseaudio
    ];
    text = ''
      qdbus org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript monitor-game >/dev/null || true
      ${tvControllers true}
      pactl list short modules | awk '/sink_name=${sink} / { print $1 }' | while read -r id; do
        pactl unload-module "$id" || true
      done
      kscreen-doctor output.${tv}.enable output.${tv}.priority.1 output.${monitor}.disable || true
    '';
  };
in

{
  systemd.user.services.monitor-game = {
    Unit = {
      Description = "Steam on the DisplayPort monitor, apart from the TV";
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = lib.getExe start;
      ExecStopPost = lib.getExe cleanup;
      # steam (programs.steam) is in the system profile
      Environment = [ "PATH=/etc/profiles/per-user/tv/bin:/run/current-system/sw/bin" ];
      TimeoutStopSec = 20;
    };
  };

  systemd.user.services.tv-only = {
    Unit = {
      Description = "Leave the DisplayPort monitor off and the TV's sound on the TV";
      After = [
        "graphical-session.target"
        "wireplumber.service"
      ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe tv-only;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  home.packages = [
    (pkgs.makeDesktopItem {
      name = "steam-monitor";
      desktopName = "Steam on the monitor";
      exec = "systemctl --user start monitor-game";
      icon = "steam";
      # Puts it in Bigscreen's Games row
      categories = [ "Game" ];
    })
  ];

  programs.plasma = {
    hotkeys.commands.monitor-game = {
      name = "Steam on the monitor";
      key = "Ctrl+Alt+G";
      command = "systemctl --user start monitor-game";
    };

    window-rules = [
      {
        description = "monitor-game: hands off";
        match.window-class = {
          value = "gamescope";
          match-whole = false;
        };
        apply =
          lib.mapAttrs
            (_: value: {
              inherit value;
              apply = "force";
            })
            {
              acceptfocus = false;
              closeable = false;
              minimize = false;
              skippager = true;
              skipswitcher = true;
              skiptaskbar = true;
            };
      }
    ];
  };
}
