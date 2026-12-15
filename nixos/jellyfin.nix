{ lib, ... }:

{
  imports = [ ./backups.nix ];

  services.jellyfin = {
    enable = true;
    openFirewall = true;
  };

  # Retry every 30 s with no limit, so it comes back by itself once there's room in storage.
  systemd.services.jellyfin = {
    unitConfig.StartLimitIntervalSec = lib.mkForce 0; # the module sets 10 min (5 tries)
    serviceConfig.RestartSec = lib.mkForce "30s";
  };

  # Users, watch history and settings. Metadata and images are fetched again on a rescan,
  # and subtitles are extracted from the media again (or re-downloaded).
  backups.paths = [ "/var/lib/jellyfin" ];
  backups.exclude = [
    "/var/lib/jellyfin/metadata"
    "/var/lib/jellyfin/transcodes"
    "/var/lib/jellyfin/data/subtitles"
  ];
}
