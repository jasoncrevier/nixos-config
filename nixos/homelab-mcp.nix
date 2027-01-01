# Scoped machine access for Open WebUI's Homelab Loop model.
#
# The agent works in its own staging clones and builds into a private Nix store
# on the dedicated SSD, so what it builds never reaches /nix/store and Harmonia's
# signed cache stays out of reach. Evaluation and dry runs do use the system's
# Nix daemon as an untrusted user, and can write .drv files to /nix/store.
# nixos-config has no credentials: stage_change only stages onto agent/* branches,
# and nothing pushes them. The one credential it holds is a deploy key with write
# access to homelab-notes alone, which all the homelab-notes tools use
# (update_punch_item, add_punch_item, delete_punch_item, update_as_built,
# seed_as_built) to commit and push in place.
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
  server = pkgs.callPackage ../pkgs/homelab-mcp.nix { };
  store = "/var/lib/homelab-mcp-store";
  work = "/var/lib/homelab-mcp/work";
  key = "/run/homelab-mcp/id_ed25519";
  sshcmd =
    "ssh -i ${key} -o IdentitiesOnly=yes "
    + "-o UserKnownHostsFile=/var/lib/homelab-mcp/known_hosts "
    + "-o StrictHostKeyChecking=accept-new";
in
{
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
      # nix_fmt runs treefmt from here, not the formatter named in the clone's
      # flake.nix: that file is writable, so a formatter taken from it would be
      # arbitrary code. This is the same formatter the flake names, fixed at
      # deploy time.
      pkgs.nixfmt-tree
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
      ExecStart = "${server.python}/bin/python ${server}/homelab-mcp.py";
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
