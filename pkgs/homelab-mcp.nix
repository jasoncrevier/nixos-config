# The homelab-mcp server script. Its tests run in the build, so a version that
# fails them can't be deployed. Used by nixos/homelab-mcp.nix.
{
  runCommand,
  python3,
  git,
}:

let
  python = python3.withPackages (p: [
    p.mcp
    p.uvicorn
  ]);
in
runCommand "homelab-mcp"
  {
    nativeBuildInputs = [
      git
      python
    ];
    passthru = { inherit python; };
  }
  ''
    export HOME=$TMPDIR
    python ${../scripts/homelab-mcp-test.py} ${../scripts/homelab-mcp.py}
    install -Dm644 ${../scripts/homelab-mcp.py} $out/homelab-mcp.py
  ''
