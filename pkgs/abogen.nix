# abogen: EPUB/PDF/text → audiobook (Kokoro TTS), here only its web UI (abogen-web).
# Not in nixpkgs. Built from the PyPI sdist against nixpkgs' kokoro/misaki/spacy.
#
# cudaSupport swaps torch for torch-bin (PyTorch's own CUDA wheel, unfree) instead of
# compiling CUDA torch; kokoro, transformers & co. then rebuild against it (pure Python).
# Left out on purpose: the PyQt6 desktop GUI and pygame (its preview player), Supertonic
# (second TTS engine, not packaged; the UI falls back to Kokoro), and static_ffmpeg, which
# downloads its own ffmpeg at runtime: a stub replaces it and nixpkgs' ffmpeg is on PATH.
{
  lib,
  python3,
  fetchPypi,
  ffmpeg,
  espeak-ng,
  mupdf,
  fetchDebianPatch,
  cudaSupport ? false,
}:

let
  python = python3.override {
    self = python;
    packageOverrides =
      final: prev:
      {
        # Python 3.14 starts multiprocessing with forkserver, so this test's lambda sometimes
        # can't be pickled (failed the 2026-12-20 lock update). spacy builds here, not from the
        # cache, because torch is swapped.
        spacy = prev.spacy.overridePythonAttrs (old: {
          disabledTests = (old.disabledTests or [ ]) ++ [ "test_span_ruler_multiprocessing" ];
        });
        # Pulled in through spacy-loggers -> wandb. With nixpkgs' ffmpeg 9 this one test can't
        # parse `ffmpeg -i`'s output for a transparent WebM (failed the 2026-12-28 lock update;
        # cache.nixos.org has no build of it either, so it's broken upstream too).
        moviepy = prev.moviepy.overridePythonAttrs (old: {
          disabledTests = (old.disabledTests or [ ]) ++ [ "test_read_transparent_video" ];
        });
        # mupdf's Python bindings don't build with nixpkgs' libclang 23 (failed the 2026-12-28
        # lock update). Same Debian patch as nixpkgs 045dd602; skipped once nixpkgs has it.
        pymupdf = prev.pymupdf.override {
          mupdf = mupdf.overrideAttrs (
            old:
            let
              isFix = p: lib.hasInfix "llvm23" (p.name or "");
            in
            {
              patches =
                (old.patches or [ ])
                ++
                  lib.optional (!lib.any isFix old.patches && lib.versionAtLeast old.version "1.28.5")
                    (fetchDebianPatch {
                      pname = "mupdf";
                      version = "1.28.2+ds1";
                      debianRevision = "4";
                      patch = "0023-fix-ftbfs-with-llvm23.diff";
                      hash = "sha256-sfWf+eBbJgaQBxv8AlulaMR6EOqVO4SNCx+odUTVT84=";
                    });
            }
          );
        };
      }
      // lib.optionalAttrs cudaSupport {
        # The CUDA wheel calls itself 2.15.0+cu132, which nixpkgs' metadata check rejects
        torch = prev.torch-bin.overridePythonAttrs { dontCheckPythonMetadata = true; };
      };
  };
  ps = python.pkgs;
in
ps.buildPythonApplication rec {
  pname = "abogen";
  version = "1.3.1";
  pyproject = true;

  src = fetchPypi {
    inherit pname version;
    hash = "sha256-IP5EwRrgEnpmTafgfPqaUqOyHUUHgJwrn3+f1EwHFMA=";
  };

  build-system = [ ps.hatchling ];

  dependencies = with ps; [
    kokoro
    misaki
    ebooklib
    beautifulsoup4
    spacy
    spacy-models.en_core_web_sm
    pymupdf
    platformdirs
    soundfile
    mutagen
    charset-normalizer
    chardet
    python-dotenv
    markdown
    flask
    numpy
    gpustat
    num2words
    httpx
    rich
    torch
  ];

  pythonRemoveDeps = [
    "pip"
    "static_ffmpeg"
    "static-ffmpeg"
    "pygame"
    "pyqt6"
    "supertonic"
  ];
  # misaki[zh] (Chinese extras) is not needed for English books
  pythonRelaxDeps = true;

  # Upstream pins python <3.13; nixpkgs' default python is newer
  postPatch = ''
    substituteInPlace pyproject.toml \
      --replace-fail 'requires-python = ">=3.10, <3.13"' 'requires-python = ">=3.10"' \
      --replace-fail '"misaki[zh]>=0.9.4"' '"misaki>=0.9.4"'
  '';

  # Stand-in for static_ffmpeg: abogen only calls add_paths() and sets run.LOCK_FILE
  postInstall = ''
    stub=$out/${python.sitePackages}/static_ffmpeg
    mkdir -p $stub
    cat > $stub/__init__.py <<'EOF'
    def add_paths(*args, **kwargs):
        """ffmpeg comes from PATH (Nix wrapper); nothing to download."""
        return True
    EOF
    echo 'LOCK_FILE = None' > $stub/run.py
  '';

  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      ffmpeg
      espeak-ng
    ])
  ];

  # Upstream's tests import the Qt GUI
  doCheck = false;

  pythonImportsCheck = [
    "abogen.webui.app"
    "abogen.webui.conversion_runner"
  ];

  # Only the web UI is kept: the Qt entry points need PyQt6
  postFixup = ''
    rm -f $out/bin/abogen $out/bin/abogen-pyqt $out/bin/.abogen-wrapped $out/bin/.abogen-pyqt-wrapped
  '';

  meta = {
    description = "Generate audiobooks from EPUBs, PDFs and text (web UI)";
    homepage = "https://github.com/denizsafak/abogen";
    license = lib.licenses.mit;
    mainProgram = "abogen-web";
    platforms = lib.platforms.linux;
  };
}
