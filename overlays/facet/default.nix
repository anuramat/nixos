# facet: scores, culls and organises a photo library, with a web gallery (`facet-viewer`);
# patched to keep the database and the downloaded weights in $XDG_DATA_HOME/facet, and the
# config and the server secret in $XDG_CONFIG_HOME/facet, rather than in the working directory
{ inputs, lib, ... }:
_final: prev:
let
  src = inputs.facet;
  inherit (lib.importTOML "${src}/pyproject.toml") project;

  client = prev.buildNpmPackage {
    pname = "facet-client";
    inherit (project) version;
    src = "${src}/client";
    nodejs = prev.nodejs_24;
    npmDepsHash = "sha256-nqZ+rKokuKmwUulg6D7Bd85bpEd0VlQeibEJ1U+vkVM=";
    env.NG_CLI_ANALYTICS = "false";
    # ng build compiles styles with sass-embedded's prebuilt dart binary
    nativeBuildInputs = [ prev.autoPatchelfHook ];
    preBuild = "autoPatchelf node_modules/sass-embedded-linux-*";
    installPhase = "cp -r dist/client/browser $out";
  };

  # 3.13, since facet isn't tested on the default 3.14
  python = prev.python313.override {
    self = python;
    packageOverrides = pfinal: psuper: {
      # nixpkgs builds torchvision's GPU ops only for CUDA, and BiRefNet needs deform_conv2d on
      # ROCm (bgm5) too; clr for hipcc's setup hook
      torchvision = psuper.torchvision.overridePythonAttrs (
        o:
        lib.optionalAttrs pfinal.torch.rocmSupport {
          nativeBuildInputs = o.nativeBuildInputs ++ [ pfinal.torch.rocmPackages.clr ];
          env = o.env // {
            FORCE_CUDA = 1;
            ROCM_PATH = pfinal.torch.rocmtoolkit_joined;
            PYTORCH_ROCM_ARCH = pfinal.torch.gpuTargetString;
          };
        }
      );

      # eyes-open and smile blendshapes; with opencv-python, as facet installs it, since its
      # own opencv-contrib-python would clash with that over cv2
      mediapipe = pfinal.buildPythonPackage rec {
        pname = "mediapipe";
        version = "0.10.35";
        format = "wheel";
        src = pfinal.fetchPypi {
          inherit pname version format;
          dist = "py3";
          python = "py3";
          platform = "manylinux_2_28_x86_64";
          hash = "sha256-25pXnfSM/+lXDNPpP2pdLdCJoRA7hGxgxbXeiiHDjbA=";
        };
        nativeBuildInputs = [ prev.autoPatchelfHook ];
        buildInputs = [ prev.libGL ];
        # sounddevice is only for recording audio
        pythonRemoveDeps = [
          "opencv-contrib-python"
          "sounddevice"
        ];
        dependencies = with pfinal; [
          absl-py
          certifi
          flatbuffers
          matplotlib
          numpy
          opencv-python
        ];
        pythonImportsCheck = [ "mediapipe.tasks.python.vision" ];
      };

      reverse-geocoder = pfinal.buildPythonPackage rec {
        pname = "reverse_geocoder";
        version = "1.5.1";
        pyproject = true;
        src = pfinal.fetchPypi {
          inherit pname version;
          hash = "sha256-Ki54G19pN22SK3j+iXjxNQyE/ODdsH4CyDTs+YtXx1w=";
        };
        build-system = [ pfinal.setuptools ];
        dependencies = with pfinal; [
          numpy
          scipy
        ];
        pythonImportsCheck = [ "reverse_geocoder" ];
      };

      # pyiqa backs the TOPIQ/LIQE scorers that every profile runs
      openai-clip = pfinal.buildPythonPackage rec {
        pname = "openai-clip";
        version = "1.0.1";
        pyproject = true;
        src = pfinal.fetchPypi {
          inherit pname version;
          hash = "sha256-zUC/LyBcCWxJUk/L/0hDOfeTtSr9bn/62Aov4QgVFyE=";
        };
        # pkg_resources is gone from setuptools 82
        postPatch = ''
          substituteInPlace clip/clip.py --replace-fail \
            'from pkg_resources import packaging' 'import packaging.version'
        '';
        build-system = [ pfinal.setuptools ];
        dependencies = with pfinal; [
          ftfy
          packaging
          regex
          torch
          torchvision
          tqdm
        ];
        pythonImportsCheck = [ "clip" ];
      };
      facexlib = pfinal.buildPythonPackage rec {
        pname = "facexlib";
        version = "0.3.0";
        pyproject = true;
        src = pfinal.fetchPypi {
          inherit pname version;
          hash = "sha256-eueEpSDrUuBVg+i/n2j3f0UIMjmsdU1kbWNQF7Sed2M=";
        };
        # setup.py reads the version it generates through locals(), which python 3.13 broke
        postPatch = "substituteInPlace setup.py --replace-fail \"locals()['__version__']\" \"'${version}'\"";
        build-system = with pfinal; [
          cython
          numpy
          setuptools
        ];
        dependencies = with pfinal; [
          filterpy
          numba
          numpy
          opencv-python
          pillow
          scipy
          torch
          torchvision
          tqdm
        ];
        pythonImportsCheck = [ "facexlib" ];
      };
      pyiqa = pfinal.buildPythonPackage rec {
        pname = "pyiqa";
        version = "0.1.16";
        pyproject = true;
        src = pfinal.fetchPypi {
          inherit pname version;
          hash = "sha256-gPuRMwJYWndIdcIktPlQaKwXvr2I9zWHbm8MO7CYjTQ=";
        };
        build-system = with pfinal; [
          setuptools
          setuptools-scm
        ];
        # training, dev tooling, the Q-Align comparison model; future is unused, and
        # unsupported on python >= 3.13
        pythonRemoveDeps = [
          "bitsandbytes"
          "datasets"
          "future"
          "pre-commit"
          "pytest"
          "ruff"
          "tensorboard"
        ];
        dependencies = with pfinal; [
          accelerate
          addict
          einops
          facexlib
          numpy
          openai-clip
          opencv-python-headless
          pandas
          pillow
          pyyaml
          requests
          scikit-image
          scipy
          sentencepiece
          timm
          torch
          torchvision
          tqdm
          transformers
          yapf
        ];
        pythonImportsCheck = [ "pyiqa" ];
      };
    };
  };

  facet-photo = python.pkgs.buildPythonPackage {
    pname = project.name;
    inherit (project) version;
    pyproject = true;
    inherit src;
    patches = [ ./xdg.patch ];
    build-system = [ python.pkgs.setuptools ];
    # for pythonImportsCheck: the import creates the XDG directories
    nativeBuildInputs = [ prev.writableTmpDirAsHomeHook ];
    # pyproject's dependencies and its `all` extra, plus torch and mediapipe, which it leaves
    # to install.sh
    dependencies =
      with python.pkgs;
      [
        accelerate
        aiosqlite
        einops
        exifread
        fastapi
        hdbscan
        httpx
        imagecodecs
        imagehash
        insightface
        jsonschema
        kornia
        mcp
        mediapipe
        numpy
        onnxruntime
        open-clip-torch
        opencv-python
        pillow
        pillow-heif
        psutil
        pyiqa
        pyjwt
        rawpy
        reverse-geocoder
        scipy
        send2trash
        sqlite-vec
        tifffile
        torch
        torchvision
        tqdm
        transformers
        uvicorn
        watchdog
        websockets
      ]
      # the kernels of Q-ReAlign's backbone, which transformers otherwise replaces with slow
      # reference code; causal-conv1d builds only for a GPU
      ++ lib.optionals (torch.cudaSupport || torch.rocmSupport) [
        causal-conv1d
        flash-linear-attention
      ];
    # api/ serves the client from <install root>/client/dist/client/browser
    postInstall = ''
      mkdir -p $out/${python.sitePackages}/client/dist/client
      ln -s ${client} $out/${python.sitePackages}/client/dist/client/browser
    '';
    pythonImportsCheck = [
      "facet"
      "viewer"
      "api.agent.server"
    ];
  };

  # so that the steps facet runs as `sys.executable facet.py ...` see the dependencies
  env = python.buildEnv.override {
    extraLibs = [ facet-photo ];
    makeWrapperArgs = [
      "--prefix PATH : ${lib.makeBinPath [ prev.exiftool ]}"
      # ROCm's profiler exports GLOG_v=2 unless it's set, and mediapipe's glog would obey that
      "--set-default GLOG_v 0"
    ];
  };
in
{
  # the env's commands, without those of the dependencies (python3, accelerate, ...)
  facet = prev.runCommand "facet-${project.version}" { meta.mainProgram = "facet"; } ''
    mkdir -p $out/bin
    ln -s ${env}/bin/facet* $out/bin
  '';
}
