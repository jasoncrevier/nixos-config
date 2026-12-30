{ lib, pkgs, ... }:

{
  imports = [ ./backups.nix ];

  services.ollama = {
    enable = true;
    host = "0.0.0.0";
    package = pkgs.ollama-cuda;
    # Pulled at every start if missing (Karakeep's gemma2:2b and llava were pulled by hand).
    # qwen3:4b-instruct: Home Assistant's fallback conversation agent (no thinking mode, so
    # spoken answers come fast). Needs tool calling for Assist to control devices, which
    # gemma2 lacks; ~3 GB of VRAM on the 1660 Ti next to Whisper.
    loadModels = [ "qwen3:4b-instruct" ];
    # Unload idle models after 5 minutes so games on the TV session get the 1660 Ti's 6 GB
    # of VRAM back. Home Assistant's Ollama integration must not send keep_alive -1 either,
    # or it overrides this.
    environmentVariables.OLLAMA_KEEP_ALIVE = "5m";
  };

  services.open-webui = {
    enable = true;
    host = "0.0.0.0";
    port = 8083;
  };

  # Open WebUI checks automation and calendar schedules in a helper it starts as
  # `python -m anyio.to_process`. nixpkgs' wrapper only gives the main process its libraries, so
  # the helper can't find anyio and saving fails with an empty "Invalid RRULE:". The helper gets
  # the rest of the paths from the main process. Set on the unit because
  # services.open-webui.environment would drop the module's telemetry opt-outs.
  systemd.services.open-webui.environment.PYTHONPATH = pkgs.python3Packages.makePythonPath [
    pkgs.python3Packages.anyio
  ];

  # The tests of two of Open WebUI's OpenTelemetry tracing packages fail with nixpkgs' newer
  # SQLAlchemy and FastAPI, which blocked the 2026-12-28 lock update. Open WebUI only loads them
  # with ENABLE_OTEL (not set here), so skip the tests; tracing itself may not work.
  # Remove once cache.nixos.org has them again.
  nixpkgs.overlays = [
    (_: prev: {
      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (
          _: pyprev:
          lib.genAttrs [
            "opentelemetry-instrumentation-fastapi"
            "opentelemetry-instrumentation-sqlalchemy"
          ] (name: pyprev.${name}.overridePythonAttrs { doCheck = false; })
          // {
            # Its test setup adds a suffix to test names through a pytest internal that
            # pytest 9.2 removed; without that line the tests run again. nixpkgs skips
            # test_add_mcmr's tests (they need a server) by those suffixed names, so skip the file
            chromadb = pyprev.chromadb.overridePythonAttrs (old: {
              postPatch = (old.postPatch or "") + ''
                sed -i 's/^\( *\)item\._nodeid = .*/\1pass/' chromadb/test/conftest.py
              '';
              disabledTestPaths = (old.disabledTestPaths or [ ]) ++ [
                "chromadb/test/property/test_add_mcmr.py"
              ];
            });
          }
        )
      ];
    })
  ];

  # Tailnet only: Karakeep and Open WebUI reach Ollama on localhost,
  # everything else (including Home Assistant) goes over Tailscale
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    11434 # Ollama
    8083 # Open WebUI
  ];

  # Chats, users and uploads. Ollama's models can be pulled again, so they're left out.
  # DynamicUser: /var/lib/open-webui is a symlink into /var/lib/private.
  backups.paths = [ "/var/lib/private/open-webui" ];
  # Downloaded embedding and Whisper models (~2 GB), fetched again when missing
  backups.exclude = [
    "/var/lib/private/open-webui/hf_home"
    "/var/lib/private/open-webui/transformers_home"
    "/var/lib/private/open-webui/data/cache"
  ];
}
