# the agents' skills: `agents.skills.NAME`, registered by the module of
# whatever the skill documents; the ones without code of their own are here,
# their text in NAME.md
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib) mkOption types;
  # skills run their commands by store path, so a skill can't refer to a
  # command that is missing from PATH
  standsFor = pkg: ''
    In this skill, `${pkg.meta.mainProgram}` stands for `${lib.getExe pkg}`:
    you MUST run it by that path.

  '';
in
{
  options.agents.skills = mkOption {
    type = types.attrsOf (
      types.submodule {
        options = {
          description = mkOption {
            type = types.str;
            description = "always in the agent's context: what the skill is for, and when to read it";
          };
          text = mkOption { type = types.lines; };
          claude = mkOption {
            type = types.lines;
            default = "";
            description = "appended to the text for claude";
          };
          commands = mkOption {
            type = types.listOf types.package;
            default = [ ];
            description = "commands that the skill runs by store path";
          };
          files = mkOption {
            type = types.attrsOf types.path;
            default = { };
            description = "name -> path, copied into the skill's directory";
          };
          userInvoked = mkOption {
            type = types.bool;
            default = false;
            description = "whether only the user invokes it, so the model isn't told about it";
          };
        };
      }
    );
  };

  config = {
    # xdg.configFile entries linking each of AGENT's skill directories into
    # AGENT/skills; agents skip a symlinked SKILL.md, but follow a symlinked
    # skill directory
    lib.agents.mkSkillLinks =
      agent:
      config.agents.skills
      |> lib.mapAttrs' (
        name: v:
        let
          skillFile = pkgs.writeText "SKILL.md" (
            lib.concatStringsSep "\n" (
              [
                "---"
                "name: ${name}"
                "description: ${v.description}"
              ]
              ++ lib.optional (v.userInvoked && agent == "claude") "disable-model-invocation: true"
              ++ [
                "---"
                (
                  lib.concatMapStrings standsFor v.commands + v.text + lib.optionalString (agent == "claude") v.claude
                )
              ]
            )
          );
          files =
            v.files
            // lib.optionalAttrs (v.userInvoked && agent == "codex") {
              "agents/openai.yaml" = pkgs.writeText "openai.yaml" ''
                policy:
                  allow_implicit_invocation: false
              '';
            };
        in
        # files are copied rather than linked, for the same reason
        lib.nameValuePair "${agent}/skills/${name}" {
          source = pkgs.runCommand "skill-${name}" { } ''
            mkdir $out
            cp ${skillFile} $out/SKILL.md
            ${lib.concatMapAttrsStringSep "\n" (n: p: "mkdir -p $out/${dirOf n}; cp -r ${p} $out/${n}") files}
          '';
        }
      );

    agents.skills = {
      explain-diff = {
        description = "explain a diff in a human-friendly way, so that the user can easily review it";
        text = builtins.readFile ./explain-diff.md;
        userInvoked = true;
      };
      iterate-spec = {
        description = "review a feature specification/implementation plan/design document (SPEC.md, PLAN.md)";
        text = builtins.readFile ./iterate-spec.md;
        userInvoked = true;
      };
      rust = {
        description = "conventions for writing, testing and building Rust code; use whenever editing or creating a Rust project";
        files.template = inputs.self.templates.rust.path;
        text = builtins.readFile ./rust.md;
      };
      web = {
        description = "conventions for building websites and web apps, and for demoing them to the user; use whenever implementing or changing something with a web interface";
        text = builtins.replaceStrings [ "@demoPort@" ] [ (toString inputs.self.consts.demoPort) ] (
          builtins.readFile ./web.md
        );
      };
      ui-design = {
        description = "visual design conventions for user interfaces (labels, fonts, colours); use whenever creating or restyling a web page or any other interface";
        text = builtins.readFile ./ui-design.md;
      };
      profiling = {
        description = "sandbox limits on debuggers, tracers and profilers; read before attaching to a process (py-spy, gdb, strace) or recording call graphs with perf";
        text = builtins.readFile ./profiling.md;
      };
      sandbox-gui-testing = {
        description = "run and screenshot GUI and terminal apps headless in the sandbox (xvfb, nested niri, zellij, tmux); read before testing an interactive app, e.g. nvim, darktable, zellij, aerc, Zotero or the agent TUIs";
        files.apps = ./sandbox-gui-testing;
        text = builtins.readFile ./sandbox-gui-testing.md;
      };
      rocm = {
        description = "what fails or silently returns wrong numbers on the AMD GPU of anuramat-bgm5 (ROCm, PyTorch, MIOpen), and the workarounds; read before running or writing anything that uses it";
        text = builtins.readFile ./rocm.md;
      };
      nix = {
        description = "reporting the progress of a long nix build; read before one that takes more than a few minutes";
        text = builtins.readFile ./nix.md;
      };
      patch = {
        description = "conventions for patches to third-party code (patch files, their messages, inline edits); read before writing or changing a patch";
        text = builtins.readFile ./patch.md;
      };
    };
  };
}
