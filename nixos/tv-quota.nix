# Caps what the tv user can store on nix-server's root SSD. Steam stages game downloads in
# tv's home there (/home/tv/.local/share/Steam/steamapps/downloading) even for games on the
# HDD libraries, and twice that filled the disk under the weekly fleet-update (39 GB on
# 2026-12-20, 64 GB on 2026-12-28). With the cap, Steam reports "not enough disk space"
# instead. Only tv's files on / count: the Steam libraries on the HDDs are other filesystems.
#
# Plain ext4 user quotas: the usrquota mount option, then quotacheck + quotaon at boot. A
# fresh quotacheck each boot keeps the numbers right after an unclean shutdown (this NVMe
# has had many) at the cost of a scan of / at startup.
#
# Check: sudo repquota -s /    (tv's usage and limits)
# Change the limits below, or for a one-off: sudo setquota -u tv 15G 20G 0 0 /

{ pkgs, ... }:

let
  # Over the soft limit Steam can keep writing for the 7-day grace period; the hard limit
  # never moves. Leaves room for Chrome profiles, shader caches and Steam's own files (~7 GB).
  soft = "15G";
  hard = "20G";
in
{
  # Takes effect at the next boot (or: sudo mount -o remount,usrquota /)
  fileSystems."/".options = [ "usrquota" ];

  environment.systemPackages = [ pkgs.quota ];

  systemd.services.tv-quota = {
    description = "Limit the tv user's space on the root SSD";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    # Before tv logs in and Steam starts writing
    before = [ "display-manager.service" ];
    path = [ pkgs.quota ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      quotaoff -u / 2>/dev/null || true
      # -c: build aquota.user from scratch, -m: don't remount read-only for the scan
      quotacheck -cum /
      quotaon -u /
      setquota -u tv ${soft} ${hard} 0 0 /
    '';
  };
}
