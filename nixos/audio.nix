{ pkgs, ... }:

{
  boot.kernelParams = [
    # Full preemption on the stock kernel (its default is lazy), in place of a realtime kernel
    "preempt=full"
    "processor.max_cstate=1"
    "usbcore.autosuspend=-1"
  ];
  boot.kernelModules = [ "snd-virmidi" ];
  boot.extraModprobeConfig = ''
    options snd-virmidi midi_devs=2
  '';

  # No global JACK emulation (services.pipewire.jack.enable is deprecated): Bitwig and REAPER
  # talk to ALSA/PipeWire directly. Start any JACK-only app with `pw-jack <app>` instead.
  environment.systemPackages = [ pkgs.pipewire.jack ];

  # Lets PipeWire's data-loop thread get realtime priority (it asks rtkit when it can't set it itself).
  # Without it Bitwig's Config Check reports PipeWire's audio thread as an ordinary thread.
  security.rtkit.enable = true;

  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;

    extraConfig.pipewire = {
      "10-clock-rate" = {
        "context.properties" = {
          "default.clock.rate" = 48000;
          "default.clock.allowed-rates" = [
            44100
            48000
          ];
          "default.clock.min-quantum" = 128;
          "default.clock.max-quantum" = 1024;
        };
      };
      "99-disable-bluez-midi" = {
        "bluez5.msbc-support" = false;
        "bluez5.midi.service" = false;
      };
    };

    wireplumber.extraConfig = {
      "99-disable-v4l2" = {
        "monitor.v4l2.properties" = {
          "v4l2.enabled" = false;
        };
      };
      "99-disable-bluez-midi-wp" = {
        "wireplumber.profiles" = {
          "main" = {
            "monitor.bluez-midi" = "disabled";
          };
        };
      };
    };
  };
}
