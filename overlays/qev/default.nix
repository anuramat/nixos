# OneJev's TypeSafe-compatible /v1/systemone server, `qev serve --llama-url URL`
_: _final: prev:
let
  # safetensors' tests need torch, which config.rocmSupport (bgm5) builds from source
  python = prev.python3.override {
    packageOverrides = _: super: {
      safetensors = super.safetensors.overridePythonAttrs { doCheck = false; };
    };
  };
in
{
  qev = python.pkgs.buildPythonApplication {
    pname = "qev";
    version = "0.1.0-unstable-2026-10-01";
    pyproject = true;
    src = prev.fetchFromGitHub {
      owner = "OmniJev";
      repo = "OneJev";
      rev = "81ce62f1597c91e46767d4d02d6ac2e18534fe94";
      hash = "sha256-CwNkcFIMXyriFe1K8z9flGOFuF4WeZiobM0XIuZQhMM=";
    };
    patches = [
      # a checkpoint with a block-bidirectional mask (mammoth-1) has each question sent as noncausal_suffix
      ./noncausal-suffix.patch
      # TypeSafe's images become qev's media: top-level `images` / `files`, then image parts of a chat state
      ./typesafe-images.patch
      ./typesafe-image-parts.patch
      # --max-image-tokens refuses larger images
      ./max-image-tokens.patch
    ];
    build-system = [ python.pkgs.setuptools ];
    dependencies = with python.pkgs; [
      transformers
      pillow
      jinja2
      pydantic
      fastapi
      uvicorn
    ];
    pythonImportsCheck = [
      "qev.server"
      "qev.llamacpp"
    ];
    meta.mainProgram = "qev";
  };
}
