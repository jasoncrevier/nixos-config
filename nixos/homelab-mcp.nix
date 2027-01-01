# Scoped machine access for Open WebUI's Homelab Loop model.
#
# The agent works in its own staging clones and builds into a private Nix store
# on the dedicated SSD, so nothing it builds reaches /nix/store and Harmonia's
# signed cache stays out of reach. nixos-config has no credentials: stage_change
# only stages onto agent/* branches, and nothing pushes them. The one credential
# it holds is a deploy key with write access to homelab-notes alone, which
# update_punch_item uses to commit and push the ledger in place.
#
# In server-secrets.yaml:
#   homelab_mcp_env = "HOMELAB_MCP_TOKEN=<32+ random characters>"  (same in Open WebUI)
#   homelab_git_key = the private half of the deploy key for homelab-notes (write access)
{
  config,
  lib,
  pkgs,
  ...
}:

let
  python = pkgs.python3.withPackages (p: [
    p.mcp
    p.uvicorn
  ]);
  store = "/var/lib/homelab-mcp-store";
  work = "/var/lib/homelab-mcp/work";
  key = "/run/homelab-mcp/id_ed25519";
  sshcmd =
    "ssh -i ${key} -o IdentitiesOnly=yes "
    + "-o UserKnownHostsFile=/var/lib/homelab-mcp/known_hosts "
    + "-o StrictHostKeyChecking=accept-new";
in
{
  # The 440 GB SSD, moved from office on 2026-12-31.
  fileSystems.${store} = {
    device = "/dev/disk/by-uuid/6d20d237-a5db-4cc4-aed4-bd75affac80c";
    fsType = "ext4";
    options = [
      "noatime"
      "nofail"
      "x-systemd.device-timeout=10"
    ];
  };

  sops.secrets.homelab_mcp_env = {
    sopsFile = ../server-secrets.yaml;
    restartUnits = [ "homelab-mcp.service" ];
  };

  sops.secrets.homelab_git_key = {
    sopsFile = ../server-secrets.yaml;
    path = key;
    owner = "homelab-mcp";
    group = "homelab-mcp";
    mode = "0400";
    restartUnits = [ "homelab-mcp.service" ];
  };

  users.users.homelab-mcp = {
    isSystemUser = true;
    group = "homelab-mcp";
  };
  # Jason fetches agent/* branches back out of these clones to review them.
  users.users.jason.extraGroups = [ "homelab-mcp" ];
  users.groups.homelab-mcp = { };

  systemd.tmpfiles.rules = [
    "d /run/homelab-mcp 0700 homelab-mcp homelab-mcp -"
    "d ${store} 0700 homelab-mcp homelab-mcp -"
    "d ${work} 0750 homelab-mcp homelab-mcp -"
  ];

  systemd.services.homelab-mcp = {
    description = "Scoped machine-access MCP server for Open WebUI";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    unitConfig.ConditionPathIsMountPoint = store;

    path = [
      pkgs.git
      pkgs.openssh
      pkgs.nix
      pkgs.coreutils
    ];

    environment = {
      HOMELAB_MCP_ROOT = work;
      HOMELAB_MCP_STORE = store;
      HOMELAB_MCP_LOG = "/var/log/homelab-mcp/audit.jsonl";
      HOMELAB_MCP_HOST = "127.0.0.1";
      HOMELAB_MCP_PORT = "8085";
      GIT_SSH_COMMAND = sshcmd;
      # nix puts its fetcher locks and git cache under $XDG_CACHE_HOME. HOME
      # is /var/empty (read-only under ProtectHome=tmpfs), so without this
      # `nix flake check` dies at "creating directory .cache/nix/fetcher-locks"
      # before evaluating anything.
      XDG_CACHE_HOME = "/var/cache/homelab-mcp";
    };

    serviceConfig = {
      ExecStart = "${python}/bin/python ${../scripts/homelab-mcp.py}";
      User = "homelab-mcp";
      Group = "homelab-mcp";
      EnvironmentFile = config.sops.secrets.homelab_mcp_env.path;
      StateDirectory = "homelab-mcp";
      # /var/cache/homelab-mcp for nix's client cache (XDG_CACHE_HOME above);
      # created owned by homelab-mcp and writable under ProtectSystem=strict.
      CacheDirectory = "homelab-mcp";
      LogsDirectory = "homelab-mcp";
      Restart = "on-failure";
      RestartSec = 10;

      ProtectSystem = "strict";
      ProtectHome = "tmpfs";
      InaccessiblePaths = [ "-/etc/nix/builder_ed25519" ];
      ReadWritePaths = [
        store
        "-/nix/var/nix/daemon-socket"
      ];
      NoNewPrivileges = true;
      PrivateTmp = true;
      # No ProtectKernelTunables: with it, nix can't set up the user namespace
      # its sandbox needs and run_check's builds fail with "this system does not
      # support the kernel namespaces that are required for sandboxing"
      # (bisected 2026-12-31). Everything else here stays on.
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
    };
  };
}
