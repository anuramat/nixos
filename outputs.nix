# vim: fdl=0 fdm=marker
{
  nixpkgs,
  nixvim,
  flake-parts,
  ...
}@inputs:
let
  inherit (nixpkgs) lib;
  # helper {{{1
  mapDir =
    func: dir:
    builtins.readDir dir
    |> lib.filterAttrs (entry: type: type == "directory" || lib.hasSuffix ".nix" entry)
    |> lib.mapAttrs' (
      entry: _:
      let
        name = lib.removeSuffix ".nix" entry;
      in
      lib.nameValuePair name (func name (dir + "/${entry}"))
    );

  mkModuleSet = mapDir (_: path: path);
  mkImportSet = args: mapDir (_: path: import path args);
  # }}}1

  # system per standalone Home Manager configuration in home-configurations/
  homeSystems = {
    anuramat-darwin = "aarch64-darwin";
    anuramat-linux = "x86_64-linux";
  };

  pkgsWithOverlay =
    system:
    import inputs.nixpkgs (
      {
        inherit system;
      }
      // (import inputs.self.sharedModules.nixpkgs { inherit inputs; }).nixpkgs
    );
in
flake-parts.lib.mkFlake { inherit inputs; } {
  imports = [
    inputs.git-hooks-nix.flakeModule
    inputs.home-manager.flakeModules.home-manager
    inputs.treefmt-nix.flakeModule
  ];
  systems = [
    "x86_64-linux"
    "aarch64-darwin"
  ];
  flake = {
    nixosModules = mkModuleSet ./nixos-modules;
    homeModules = mkModuleSet ./home-modules;
    nixosConfigurations = mapDir (
      name: module:
      inputs.nixpkgs.lib.nixosSystem {
        modules = [
          module
          { networking.hostName = name; }
        ]
        ++ lib.optional inputs.self.hosts.${name}.local inputs.self.nixosModules.local;
        specialArgs = {
          inherit inputs;
        };
      }
    ) ./nixos-configurations;
    homeConfigurations = mapDir (
      name: module:
      inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = pkgsWithOverlay homeSystems.${name};
        modules = [ module ];
        extraSpecialArgs = {
          inherit inputs;
        };
      }
    ) ./home-configurations;

    # static host registry; each host asserts its own entry against its
    # actual config in nixos-modules/base/hosts.nix; entries override the
    # defaults, `description` is required
    hosts =
      let
        defaults = {
          system = "x86_64-linux";
          # "default": every other host builds on it and substitutes from it;
          # "on-demand": only when asked to, e.g. `--builders ssh-ng://HOST`,
          # `--extra-substituters http://HOST:5000`
          builder = null;
          # its nix max-jobs, and, if it's a default builder, which needs a number
          # then, the builds each client runs on it at once: Nix offers each build to
          # a builder first, and builds locally only when its slots are full
          maxJobs = "auto";
          local = false; # physical machine: gets nixosModules.local
          alias = null; # for ssh, `just build` and `just push`
        };
      in
      lib.mapAttrs (_: host: defaults // host) {
        anuramat-bgm5 = {
          description = "GPU workstation: AMD Strix Halo, 128GB URAM";
          builder = "default";
          maxJobs = 32; # one per thread
          local = true;
          alias = "b";
        };
        anuramat-f12 = {
          description = "edc laptop: framework 12, 16GB RAM, i5-1334U";
          local = true;
          alias = "f";
        };
        anuramat-ll7 = {
          description = "laptop: Lenovo Legion, 96GB RAM, Intel iGPU + NVIDIA dGPU";
          builder = "on-demand";
          local = true;
          alias = "l";
        };
        anuramat-root = {
          description = "server: 4GB ram, 4 vCPU; personal website";
          alias = "r";
        };
      };

    # constants shared by NixOS, Home Manager and nixvim modules, read directly
    # as `inputs.self.consts`
    consts = {
      # the primary account's identity
      user = {
        username = "anuramat";
        name = "Arsen Nuramatov";
        email = "x@ctrl.sn";
        timeZone = "Europe/Berlin";
        locale = "en_US.UTF-8";
        location = "Heidelberg, Germany";
      };

      # the unprivileged accounts that other hosts ssh into: sandboxed agents, on
      # every host (nixos-modules/base/agent.nix), and remote builds, on hosts
      # flagged `builder` in `hosts` (nixos-modules/base/builder.nix)
      agent = rec {
        username = "agent";
        homeDir = "/home/${username}";
        # a directory per topic, for what the sandboxed agents on a host keep
        # outside the repos, and for the sessions of `agent-spawn --scratch`,
        # which are blind, see home-modules/heavy-linux/agents/sandbox.nix
        scratchDir = "${homeDir}/scratch";
        # of secrets/agent.age, the key that the sandboxes have
        publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINEDuJzoF9hhYfPWeV8wA0QEiFzvtdtqLwFa6gRCh5Vt";
      };
      builder.username = "builder";

      # designated LLM inference endpoint: /v1/systemone decision models
      llama = {
        host = "anuramat-bgm5";
        port = 11343;
        # /v1/systemone decision models
        decisionPort = 11344;
      };

      # shellcheck warnings disabled everywhere: the user's shellcheckrc,
      # writeShellApplication scripts and the pre-commit hook
      excludeShellChecks = [
        "SC2016" # expansion in '' won't work
        "SC2059" # don't use variables in printf format string
        "SC2292" # prefer [[]] over []
        "SC2139" # unintended? expansion in an alias (alias a="$test" instead of '$test')
        "SC2250" # use braces even if not necessary
        "SC1003" # trying to escape a single quote?
        "SC2312" # return value is masked by $()
        "SC2154" # referenced but not assigned, e.g. $XDG_CONFIG_HOME
      ];

      # the host that holds the only unattended session on the cluster, and the
      # account there that agents reach it through
      # (nixos-configurations/anuramat-root/uc3)
      uc3.hub = {
        host = "anuramat-root";
        username = "uc3";
      };

      # the hub of the fleet's shared state, events and messages
      # (overlays/fleet), which every host's daemon connects to over the
      # tailnet (nixos-configurations/anuramat-root/fleet)
      fleet = {
        host = "anuramat-root";
        port = 7470;
      };

      # open to the tailnet on every host, for ad-hoc servers; agents are told
      # to run their demos on it
      demoPort = 12345;
    };

    # per-host key material discovered from nixos-configurations/*/keys/ {{{1
    keys =
      let
        cacheFilename = "cache.pem.pub";
      in
      mapDir (
        host: hostDir:
        let
          keyDir = hostDir + "/keys";
          clientKeyFiles =
            builtins.readDir keyDir
            |> builtins.attrNames
            |> builtins.filter (f: lib.hasSuffix ".pub" f && f != cacheFilename)
            |> map (f: keyDir + /${f});
        in
        assert lib.assertMsg (builtins.pathExists keyDir)
          "nixos-configurations/${host}/keys/ is missing (expected *.pub, known_hosts, ${cacheFilename})";
        {
          inherit clientKeyFiles;
          clientKeys = clientKeyFiles |> map builtins.readFile |> map lib.trim;
          knownHostsFile = keyDir + /known_hosts;
          cacheKey = builtins.readFile (keyDir + /${cacheFilename});
          # null until syncthing has run on the host
          syncthingId =
            let
              f = keyDir + /syncthing-id;
            in
            if builtins.pathExists f then lib.trim (builtins.readFile f) else null;
          knownHostsKeys =
            builtins.readFile (keyDir + /known_hosts)
            |> lib.splitString "\n"
            |> lib.filter (v: v != "")
            |> map (
              v:
              v
              |> lib.splitString " "
              |> lib.drop 1
              |> lib.concatStringsSep " "
            );
        }
      ) ./nixos-configurations;
    # }}}1

    overlays = mkImportSet { inherit inputs lib; } ./overlays;
    nixvimModules = mkModuleSet ./nixvim-modules;
    sharedModules = mkModuleSet ./shared-modules;
    templates = mapDir (name: path: {
      inherit path;
      description = "${name} project";
    }) ./templates;
  };

  perSystem =
    {
      config,
      system,
      ...
    }@args:
    let
      argsWithInputs = args // {
        inherit inputs pkgs;
      };
      pkgs = pkgsWithOverlay system;
    in
    (mkImportSet argsWithInputs ./parts)
    // {
      legacyPackages = pkgs;
      checks = # {{{1
        (
          inputs.self.hosts
          |> lib.filterAttrs (_: host: host.system == system)
          |> lib.mapAttrs' (
            name: _:
            lib.nameValuePair "host-${name}" (
              pkgs.runCommand "host-${name}" {
                drv =
                  builtins.unsafeDiscardOutputDependency
                    inputs.self.nixosConfigurations.${name}.config.system.build.toplevel.drvPath;
              } "echo $drv >$out"
            )
          )
        )
        # same, for the standalone Home Manager configurations
        // (
          homeSystems
          |> lib.filterAttrs (_: homeSystem: homeSystem == system)
          |> lib.mapAttrs' (
            name: _:
            lib.nameValuePair "home-${name}" (
              pkgs.runCommand "home-${name}" {
                drv =
                  builtins.unsafeDiscardOutputDependency
                    inputs.self.homeConfigurations.${name}.activationPackage.drvPath;
              } "echo $drv >$out"
            )
          )
        )
        // {
          # build each neovim variant and run it headless to catch startup errors
          neovim = nixvim.lib.${system}.check.mkTestDerivationFromNvim {
            name = "neovim";
            nvim = config.packages.neovim;
          };
          neovim-minimal = nixvim.lib.${system}.check.mkTestDerivationFromNvim {
            name = "neovim-minimal";
            nvim = config.packages.neovim-minimal;
          };
        };
      # }}}1
      packages =
        let
          mkNvim =
            module:
            nixvim.legacyPackages.${system}.makeNixvimWithModule {
              extraSpecialArgs = {
                inherit inputs;
              };
              inherit module;
            };
        in
        {
          neovim = mkNvim {
            imports = with inputs.self.nixvimModules; [
              base
              heavy
            ];
          };
          neovim-minimal = mkNvim inputs.self.nixvimModules.base;
        }
        # a VM test, built on demand
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          fleet-test = import ./home-modules/linux/fleet/test.nix { inherit inputs pkgs; };
        };
      devShells = {
        default = pkgs.mkShell {
          packages = with pkgs; [
            neovim
            zellij
            git
            nh
            just
            fd
            nixfmt
          ];
          # git-hooks.nix roots only the config, but the hook it installs runs
          # pre-commit by its store path, which would otherwise get collected
          shellHook = ''
            ${config.pre-commit.installationScript}
            nix-store --add-root "$(git rev-parse --git-common-dir)/pre-commit-root" --indirect \
              -r ${config.pre-commit.settings.package} >/dev/null
          '';
        };
        # for the crate in overlays/fleet
        fleet = pkgs.mkShell {
          inputsFrom = [ pkgs.fleet ];
          packages = with pkgs; [
            cargo-insta
            clippy
            rustfmt
          ];
        };
        # for the watchapp in nixos-configurations/anuramat-root/pebble/app
        pebble = inputs.pebble.pebbleEnv.${pkgs.stdenv.hostPlatform.system} { };
        # for the crate in overlays/typst-eq/daemon
        typst-eq = pkgs.mkShell {
          inputsFrom = [ pkgs.typst-eq ];
          packages = with pkgs; [
            cargo-insta
            clippy
          ];
        };
      };
    };
}
