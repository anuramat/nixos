{
  pkgs,
  config,
  lib,
  inputs,
  ...
}:
let
  inherit (lib)
    escapeShellArgs
    getName
    getExe
    concatMap
    ;

  mkArgs =
    {
      flag,
      paths,
      doublePath,
    }:
    let
      argsSingle =
        x:
        (
          [
            flag
            x
          ]
          ++ lib.optional doublePath x
        );
    in
    paths |> concatMap argsSingle |> escapeShellArgs;

  relaySockets =
    config.agents.relays
    |> lib.attrNames
    |> map (n: "${n}.sock")
    |> escapeShellArgs;

  # every host takes the session's name, see sessions/, e.g. as the owner of
  # a job; `uc3` is the hub, which also takes UC3_HUB, a request other than a
  # command for the cluster
  sshConfig = pkgs.writeText "ssh_config" ''
    Include ''${XDG_RUNTIME_DIR}/agent-session/ssh_config
    Host uc3
      HostName ${inputs.self.consts.uc3.hub.host}
      User ${inputs.self.consts.uc3.hub.username}
      SendEnv UC3_HUB
    Host *
      User ${inputs.self.consts.agent.username}
      IdentityFile ${config.lib.secrets.agent.path}
      IdentitiesOnly yes
      GlobalKnownHostsFile ${
        inputs.self.keys |> lib.mapAttrsToList (_: k: k.knownHostsFile) |> lib.concatStringsSep " "
      }
  '';
in
{
  options.agents.sandbox = {
    rwDirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "paths bound read-write into every agent sandbox, if they exist";
    };
    roDirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "paths bound read-only into every agent sandbox, if they exist";
    };
    hiddenPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = ''
        paths that are empty in a blind sandbox, the one of a session started
        under `consts.agent.scratchDir`, which is for ideas independent of the
        ones that the projects, the notes and the other sessions already have
      '';
    };
  };

  config.agents.sandbox = {
    rwDirs = [
      # just the crate cache: CARGO_HOME/bin is in PATH, ahead of the sudo
      # wrapper
      "${config.home.sessionVariables.CARGO_HOME}/registry"
      "${config.home.sessionVariables.CARGO_HOME}/git"
      config.programs.go.env.GOPATH
      "${config.home.homeDirectory}/.npm"
      # nix eval/fetcher/git caches;
      # NOTE read-only would break sqlite locking
      "${config.xdg.cacheHome}/nix"
      # MIOpen (ROCm) keeps its tuning databases and their lock files here
      "${config.xdg.configHome}/miopen"
      inputs.self.consts.agent.scratchDir
    ];
    hiddenPaths = [
      config.home.sessionVariables.GHQ_ROOT
      "/etc/nixos"
      "${config.home.homeDirectory}/notes"
      config.lib.agents.userSharedDir
      # the other topics, and jobs, which keep copies of the repos, here and on
      # the hosts that the key is for
      inputs.self.consts.agent.homeDir
      config.lib.secrets.agent.path
    ];
    roDirs =
      let
        homePaths =
          [
            ".bashrc"
            ".bash_profile"
            ".profile"
          ]
          |> map (p: "${config.home.homeDirectory}/${p}");
        # the rest is hidden, as apps keep logins there, e.g. browser profiles
        configPaths =
          [
            "claude"
            "codex"
            "darktable" # for tests, see the sandbox-gui-testing skill
            "fontconfig" # the fonts of the user's profile
            "git"
            "go" # GOPATH
            "nixpkgs" # allowUnfree
            "nvim" # for tests too
            "ripgrep" # RIPGREP_CONFIG_PATH, an error if missing
            "shellcheckrc"
            "yamllint"
          ]
          |> map (p: "${config.xdg.configHome}/${p}");
      in
      [
        "/nix"
        "/bin"
        "/usr"
        "/etc"
        "/lib"
        "/lib64"

        "/run/current-system"
        # GPU drivers (vulkan ICDs, libGL), for the /dev/dri and /dev/kfd binds
        "/run/opengl-driver"
        "/run/systemd/resolve/stub-resolv.conf"
        "/var/log"

        config.lib.secrets.tgfy-token.path
        config.lib.secrets.tgfy-id.path
        config.lib.secrets.agent.path
        inputs.self.consts.agent.homeDir

        config.home.sessionVariables.XDG_BIN_HOME
        config.lib.agents.userSharedDir
        "${config.home.homeDirectory}/notes"
        # the other repositories; the one an agent works in is bound read-write over this
        config.home.sessionVariables.GHQ_ROOT
      ]
      ++ homePaths
      ++ configPaths;
  };

  config.lib.agents.mkPackage =
    {
      package,
      wrapperName ? package.meta.mainProgram,
      args ? [ ],
      extraRwDirs ? [ ],
      extraTmpDirs ? [ ], # empty in every sandbox, even under the read-write dirs
      agentDir ? null, # name of subdir in xdg dirs
      env ? { },
      tokens ? (_: { }),
      blindRwDirs ? [ ], # shown in a blind sandbox despite hiddenPaths; bash words, which can use $cwd
    }:
    let
      cmd = "${getExe package} ${escapeShellArgs args}";
      preamble =
        # bash
        ''
          unset GIT_EXTERNAL_DIFF
          ${config.lib.home.mkAgenixExportScript tokens}
          ${config.lib.shell.exportAll env}
        '';
      # cheap to build, and substituting it from a slow cache drags in the wrapped package
      derivationArgs = {
        allowSubstitutes = false;
        preferLocalBuild = true;
      };

      sandboxed =
        let

          rwDirs =
            let
              agentDirs = lib.optionals (agentDir != null) (
                map (v: "${v}/${agentDir}") [
                  config.xdg.cacheHome
                  config.xdg.configHome
                  config.xdg.dataHome
                  config.xdg.stateHome
                ]
              );
            in
            mkArgs {
              flag = "--bind-try";
              doublePath = true;
              paths = config.agents.sandbox.rwDirs ++ agentDirs ++ extraRwDirs;
            };

          tmpDirs = mkArgs {
            flag = "--tmpfs";
            doublePath = false;
            paths = [
              config.xdg.cacheHome
              config.xdg.configHome
              config.xdg.dataHome
              config.xdg.stateHome
            ];
          };

          extraTmp = mkArgs {
            flag = "--tmpfs";
            doublePath = false;
            paths = extraTmpDirs;
          };

          roDirs = mkArgs {
            flag = "--ro-bind-try";
            doublePath = true;
            paths = config.agents.sandbox.roDirs;
          };

        in
        pkgs.writeShellApplication {
          name = wrapperName;
          inherit derivationArgs;
          runtimeInputs = with pkgs; [
            bubblewrap
          ];
          text =
            preamble
            +
            # bash
            ''
              # in a terminal, the agent reports its state to its zellij
              # pane, which the lock of its directory depends on, see sessions/
              [ -n "''${ZELLIJ_PANE_ID-}" ] || [ ! -t 1 ] || {
                echo "${wrapperName}: not in a zellij pane" >&2
                exit 1
              }
              workspaceDirs=()
              cwd=$(pwd -P)
              ownDirs=("$cwd")
              if [[ $cwd == ${inputs.self.consts.agent.scratchDir}/* ]]; then
                # blind, see hiddenPaths
                for i in ${escapeShellArgs config.agents.sandbox.hiddenPaths}; do
                  if [ -d "$i" ]; then
                    workspaceDirs+=(--tmpfs "$i")
                  elif [ -e "$i" ]; then
                    workspaceDirs+=(--ro-bind ${pkgs.emptyFile} "$i")
                  fi
                done
                ownDirs+=(${toString blindRwDirs})
              elif [ ! -d .git ]; then
                # git isn't asked where the root is: the agents can write to its
                # config, where core.worktree can name any parent of the repo
                echo "${wrapperName}: not in the root of a git repo" >&2
                exit 1
              fi
              # by descriptors: other sandboxes can write to the parents of
              # some, and could put a symlink to anywhere in their place
              for i in "''${ownDirs[@]}"; do
                mkdir -p "$i"
                exec {fd}<"$i"
                [ "$(readlink "/proc/$$/fd/$fd")" = "$i" ] || {
                  echo "${wrapperName}: $i is a symlink" >&2
                  exit 1
                }
                workspaceDirs+=(--bind-fd "$fd" "$i")
              done

              export TMPDIR="''${TMPDIR:-/tmp}"
              runtimeDir="''${XDG_RUNTIME_DIR:-/run/user/$UID}"
              runtimeBinds=()
              # relays, see relay/
              for i in ${relaySockets}; do
                runtimeBinds+=(--bind-try "$runtimeDir/$i" "$runtimeDir/$i")
              done
              # the session's directory, see sessions/, named after bwrap's
              # pid, which is ours; the ones of dead sessions are removed; it's
              # bound at a path of its own, as a sandbox started in this one
              # keeps its sessions under the same name, by pids of its own
              for i in "$runtimeDir"/agent-sessions/*; do
                [ -e "/proc/''${i##*/}" ] || rm -rf "$i"
              done
              sessionDir=$runtimeDir/agent-sessions/$$
              rm -rf "$sessionDir"
              mkdir -p "$sessionDir/inbox"
              export AGENT_SESSION_DIR=$runtimeDir/agent-session
              runtimeBinds+=(--bind "$sessionDir" "$AGENT_SESSION_DIR")
              # --unshare-pid: when the agent exits, the kernel kills everything
              # it started, including detached (setsid/nohup) processes;
              # argv0 marks the session, see sessions/
              exec -a agent-sandbox:${wrapperName} bwrap \
                --die-with-parent \
                --unshare-pid \
                --proc /proc \
                --dev /dev \
                --dev-bind-try /dev/dri /dev/dri \
                --dev-bind-try /dev/kfd /dev/kfd \
                --ro-bind-try /sys /sys \
                --tmpfs /tmp \
                --tmpfs "$TMPDIR" \
                "''${runtimeBinds[@]}" \
                \
                ${tmpDirs} \
                ${roDirs} \
                --tmpfs /etc/ssh \
                --ro-bind ${sshConfig} /etc/ssh/ssh_config \
                --ro-bind ${pkgs.emptyFile} ${config.lib.git.githubSsh} \
                ${rwDirs} \
                ${extraTmp} \
                "''${workspaceDirs[@]}" \
                --remount-ro ${config.xdg.configHome} \
                \
                ${cmd} "$@"
            '';
        };

    in
    pkgs.symlinkJoin {
      name = (getName package) + "-wrapper";
      paths = [
        package
      ];
      postBuild = ''
        rm -f "$out/bin/${package.meta.mainProgram}"
        ln -s ${getExe sandboxed} "$out/bin/${sandboxed.name}"
      '';
    };
}
