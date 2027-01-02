# Nextcloud MCP server (github.com/cbcoutinho/nextcloud-mcp-server) for Open WebUI (ai.nix):
# lets models there look up calendar events and to-dos, and create/update events (Meal
# planner slots on the shared calendar). The wrapper (scripts/nextcloud-mcp-readonly.py)
# drops every tool that isn't on its list: no deletes, no attendee or bulk tools.
#
# Separate from the server behind Claude's connector, which doesn't run on this machine.
#
# Published on 127.0.0.1 only, so not reachable from the LAN or the tailnet. Programs on this
# machine can open the port, but the wrapper turns them away without the access token.
# Open WebUI has the token in its own settings (Admin Settings > Integrations).

{ config, lib, ... }:

{
  imports = [ ./podman.nix ];

  # In server-secrets.yaml (only nix-server can read it), as an env file:
  # NEXTCLOUD_HOST=https://<nextcloud's name>
  # NEXTCLOUD_USERNAME=<user>
  # NEXTCLOUD_PASSWORD=<an app password: Nextcloud > Settings > Security>
  # MCP_ACCESS_TOKEN=<32+ random characters>  (the same one goes in Open WebUI)
  # The app password itself isn't read-only, Nextcloud has no such thing.
  sops.secrets.nextcloud_mcp_env = {
    sopsFile = ../server-secrets.yaml;
    restartUnits = [ "podman-nextcloud-mcp.service" ];
  };

  virtualisation.oci-containers.containers."nextcloud-mcp" = {
    # Pinned by digest, since the wrapper patches this version. After an update, check that
    # it still starts: it refuses to when the tools don't match.
    image = "ghcr.io/cbcoutinho/nextcloud-mcp-server:0.265.0@sha256:91a28c888ea0994be0af6c726d58e0e02a9fcb9535efe95202d0586bec940d74";
    entrypoint = "/opt/venv/bin/python";
    cmd = [
      "/wrapper.py"
      "--host=0.0.0.0" # inside the container
      "--port=8000"
      "--enable-app=calendar"
    ];
    environment = {
      MCP_DEPLOYMENT_MODE = "single_user_basic";
      TZ = config.time.timeZone;
    };
    environmentFiles = [ config.sops.secrets.nextcloud_mcp_env.path ];
    ports = [ "127.0.0.1:8084:8000" ];
    volumes = [ "${../scripts/nextcloud-mcp-readonly.py}:/wrapper.py:ro" ];
    log-driver = "journald";
    extraOptions = [
      "--read-only" # keeps nothing: podman still gives it a tmpfs /tmp
      "--cap-drop=ALL"
      "--security-opt=no-new-privileges"
      "--memory=1g"
    ];
  };

  systemd.services."podman-nextcloud-mcp".serviceConfig = {
    Restart = lib.mkOverride 90 "always";
    RestartSec = 30;
  };
}
