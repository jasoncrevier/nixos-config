# abogen web UI: EPUB/PDF/text → audiobook with Kokoro TTS on the 1660 Ti.
# http://nix-server:8808 over Tailscale only (no login of its own, so not on the LAN).
# Finished books go to Audiobookshelf on Contabo with abogen's built-in push
# (Settings → Integrations → Audiobookshelf: https://audiobookshelf.nullvoid.club,
# library + folder, and an ABS API token), or download the .m4b from the job page.
#
# VRAM: a job loads Kokoro-82M (~1–2 GB while it runs) and frees it after; the idle
# process keeps a small CUDA context. Don't convert while gaming on the TV if the game
# needs the whole 6 GB, or untick GPU in abogen's settings to run on the CPU.

{ pkgs, ... }:

let
  abogen = pkgs.callPackage ../pkgs/abogen.nix { cudaSupport = true; };
  port = 8808;
  state = "/var/lib/private/abogen"; # DynamicUser: /var/lib/abogen links here
in
{
  imports = [ ./backups.nix ];

  systemd.services.abogen = {
    description = "abogen audiobook generator (web UI)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];

    environment = {
      ABOGEN_HOST = "0.0.0.0";
      ABOGEN_PORT = toString port;
      ABOGEN_SETTINGS_DIR = "/var/lib/abogen/config";
      ABOGEN_UPLOAD_ROOT = "/var/lib/abogen/uploads";
      ABOGEN_OUTPUT_DIR = "/var/lib/abogen/outputs";
      ABOGEN_OUTPUT_ROOT = "/var/lib/abogen/outputs";
      ABOGEN_TEMP_DIR = "/var/cache/abogen/tmp";
      ABOGEN_VOICE_CACHE_DIR = "/var/cache/abogen/voices";
      # Kokoro's model and voices, downloaded from Hugging Face on first use
      HF_HOME = "/var/cache/abogen/huggingface";
      HOME = "/var/lib/abogen";
    };

    serviceConfig = {
      ExecStart = "${abogen}/bin/abogen-web";
      DynamicUser = true;
      StateDirectory = "abogen";
      CacheDirectory = "abogen";
      Restart = "on-failure";
      RestartSec = "10s";
      # Conversions are CPU-heavy outside the GPU part (text, ffmpeg): keep the TV,
      # Jellyfin and the game servers responsive
      Nice = 10;
      IOSchedulingClass = "idle";
      # The GPU device nodes (/dev/nvidia*) must stay visible
      PrivateDevices = false;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];

  # Settings (incl. the Audiobookshelf token) and the job list. Uploads and outputs
  # can be made again from the books; the model cache is re-downloaded.
  backups.paths = [ "${state}/config" ];
}
