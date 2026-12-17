# KitchenOwl MCP server (github.com/wladbelsky/kitchen-owl-mcp): lets Claude's custom
# connector read and edit KitchenOwl's shopping lists, recipes and meal plan.
# Users sign in with their own KitchenOwl login (OAuth 2.1 built into this server);
# it then holds a KitchenOwl long-lived token per connection, visible and revocable
# in KitchenOwl's settings as "MCP: <client> (<date>)".
#
# Listens on 127.0.0.1 only. grunt's Nginx Proxy Manager (host network) fronts it for
# the public name, which Racknerd's NPM forwards here over the tailnet. That chain and
# the name live in the NPMs and the sops file, not in this public repo.

{
  config,
  lib,
  ...
}:

{
  imports = [
    ./backups.nix
    ./podman.nix
  ];

  # In secrets.yaml (the default sops file), as an env file:
  # MCP_SECRET_KEY=<openssl rand -hex 32>  (changing it drops every connection)
  # MCP_PUBLIC_URL=https://<public name>
  # OAUTH_ALLOWED_USERS=<comma-separated KitchenOwl usernames>
  sops.secrets.kitchenowl_mcp_env = { };

  # OAuth clients and the encrypted KitchenOwl tokens (SQLite, copied safely by
  # backups.nix). Losing it only means reconnecting the connector.
  backups.paths = [ "/var/lib/kitchenowl-mcp" ];

  # The image is distroless "nonroot": uid/gid 65532
  systemd.tmpfiles.rules = [
    "d /var/lib/kitchenowl-mcp 0750 65532 65532 -"
  ];

  virtualisation.oci-containers.containers."kitchenowl-mcp" = {
    image = "ghcr.io/wladbelsky/kitchen-owl-mcp:0.2.0";
    environment = {
      # KitchenOwl is published on grunt's tailnet IP only (kitchenowl.nix)
      KITCHENOWL_URL = "http://100.114.139.101:8080";
      MCP_LISTEN_ADDR = "127.0.0.1:8082";
      MCP_TRUST_PROXY = "true";
      TZ = config.time.timeZone;
      # Defaults, spelled out: 1 h access tokens, refreshed for up to 30 days idle
      OAUTH_ACCESS_TOKEN_TTL = "1h";
      OAUTH_REFRESH_TOKEN_TTL = "720h";
    };
    volumes = [
      "/var/lib/kitchenowl-mcp:/data:rw"
    ];
    dependsOn = [ "kitchenowl" ];
    log-driver = "journald";
    extraOptions = [
      # Host network so it can reach KitchenOwl's tailnet bind and NPM can reach 127.0.0.1:8082.
      # Nothing is published, so the port isn't reachable from the LAN or the tailnet.
      "--network=host"
      "--read-only"
      "--cap-drop=ALL"
      "--security-opt=no-new-privileges"
      "--memory=128m"
      "--env-file=${config.sops.secrets.kitchenowl_mcp_env.path}"
    ];
  };
  systemd.services."podman-kitchenowl-mcp" = {
    serviceConfig = {
      Restart = lib.mkOverride 90 "always";
      RestartSec = 10;
    };
  };
}
