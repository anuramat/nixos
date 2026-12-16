# the fleet monitor: fleet-poll-NAME user services keep
# $XDG_STATE_HOME/fleet/NAME.json up to date: `hub` with the sections that the
# hub (`consts.fleet`, nixos-configurations/anuramat-root/fleet) has, the
# other hosts', which every host with a monitor pushes its own to
# (fleet-push), the hub's own, which it probes, and uc3's, from the uc3 hub
# next to it; and `tokens` with the AI providers' usage limits; the current
# host's section is cheap enough to probe on demand; `fleet --json` gathers
# them, and
# both the noctalia widget and `fleet` itself render that, laid out by
# layout.luau; a section is a node
# with `name`, `at` (seconds since the epoch of the last successful fetch),
# `err` (the last fetch's error) and `offline` (the host was unreachable on the
# last fetch, which greys out the section):
#   NODE = { cells: [CELL], children: [NODE], key? }
#   CELL = { text, style?, width? } | { since } | { until }
# a section's cells go to its header, after its name, and each child is a row,
# followed by its own children, indented; the widget can fold a node that has
# children, and remembers it by the node's `key`, by default its first cell's
# `text`, which has to be unique among its siblings; `style` is a noctalia
# color role (default on_surface), `width` the length in characters that
# `text` is wrapped at, unless it's the row's last cell, which is wrapped at
# the end of the row; `since` and `until` are seconds since the epoch,
# rendered relative to now
# the color roles, by their meaning in the monitor:
#   primary             title: section names, the projects with sessions
#                       that are working or blocked
#   outline             muted: metadata (times, battery, groups) and inactive
#                       states (offline hosts' sections)
#   on_surface_variant  secondary: descriptions and side details
#   on_surface          body: plain cells
#   error               alert: errors, overdue ETAs, an awake dGPU, the quiet
#                       profile, sessions that are blocked or have failed
{
  lib,
  config,
  osConfig ? null,
  pkgs,
  inputs,
  ...
}:
let
  inherit (config.lib.shellcheck) excludeShellChecks;
  probe = pkgs.callPackage ./probe.nix {
    inherit inputs;
    sessionsProbe = config.lib.agents.sessions.probe;
  };
  # unknown on standalone Home Manager, where every host is polled as a remote one
  localHost = if osConfig == null then "" else osConfig.networking.hostName;
  dir = "${config.xdg.stateHome}/fleet";
  script =
    name: runtimeInputs: text:
    pkgs.writeShellApplication {
      inherit
        name
        runtimeInputs
        text
        excludeShellChecks
        ;
    };

  hub = inputs.self.consts.fleet.host;
  fromHub = "${lib.getExe pkgs.openssh} _bg-${hub} fleet-hub";
  # prints this host's section
  probed = script "fleet-local" [ pkgs.jq ] ''
    out=$(${lib.getExe probe})
    jq -nR -L ${./.} -L ${config.lib.agents.sessions.jq} -f ${./host.jq} <<<"$out"
  '';
  # the names of the sections that `fleet-hub get` prints
  hubSections = (lib.attrNames inputs.self.hosts |> lib.remove localHost) ++ [ "uc3" ];
  # sends the hub this host's section when it changes, and every 20 seconds
  # as a sign of life: a host that gave none for a minute is offline there
  push = script "fleet-push" [ pkgs.coreutils ] ''
    last="" sent=0
    while :; do
      if new=$(${lib.getExe probed}) && { [ "$new" != "$last" ] || ((SECONDS - sent >= 20)); }; then
        ! ${fromHub} push ${localHost} <<<"$new" || last=$new sent=$SECONDS
      fi
      sleep 5
    done
  '';
  # name -> poll interval in seconds and the command printing the object that
  # fleet-poll keeps in NAME.json
  pollers = [
    {
      # the hub probes its own section with the script it's sent, and has
      # uc3's snapshot fetched every minute while a monitor reads it
      name = "hub";
      interval = 5;
      cmd = script "fleet-hub-get" [ ] "${fromHub} get <${probe.script}";
    }
    {
      # the CLIs' own access tokens are used, and left to the CLIs to renew: an
      # expired one isn't sent, and fails its provider until the CLI's next run
      # renews it
      name = "tokens";
      interval = 300;
      cmd =
        script "fleet-tokens"
          [
            pkgs.curl
            pkgs.jq
          ]
          ''
            # the credentials are located by the session variables, which user services don't get
            set +u
            # shellcheck source=/dev/null
            . ${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh
            set -u
            # usage URL ARGS...: GETs URL with the headers on stdin (keeping the
            # tokens off the command line), or prints {error}
            usage() {
              local out
              if out=$(curl -fsS --max-time 20 -H @- "$@" 2>&1); then echo "$out"; else jq -n --arg e "$out" '{error: $e}'; fi
            }
            creds=$CLAUDE_CONFIG_DIR/.credentials.json
            if jq -e '.claudeAiOauth.expiresAt > now * 1000' "$creds" >/dev/null; then
              claude=$(jq -r '"Authorization: Bearer \(.claudeAiOauth.accessToken)"' "$creds" |
                usage https://api.anthropic.com/api/oauth/usage -H 'anthropic-beta: oauth-2025-04-20')
            else
              claude='{"error": "token expired"}'
            fi
            auth=$CODEX_HOME/auth.json
            # the expiry of a JWT, whose payload is base64url without padding
            if jq -e '.tokens.access_token | split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson | .exp > now' "$auth" >/dev/null; then
              codex=$(jq -r '.tokens | "Authorization: Bearer \(.access_token)\nChatGPT-Account-Id: \(.account_id)"' "$auth" |
                usage https://chatgpt.com/backend-api/wham/usage)
            else
              codex='{"error": "token expired"}'
            fi
            jq -n --argjson claude "$claude" --argjson codex "$codex" -f ${./tokens.jq}
          '';
    }
  ];
  poll = script "fleet-poll" (with pkgs; [
    coreutils
    jq
  ]) (builtins.readFile ./poll.sh);
  # usage: fleet [--json | watch]
  # prints the sections, laid out like the widget does, in the terminal's
  # width (`COLUMNS=N fleet` for another one); `watch` keeps redrawing them,
  # every second
  fleet =
    script "fleet"
      (with pkgs; [
        coreutils
        jq
        lune
        ncurses
      ])
      ''
        # this host's section, the hub's ones, each with the error of the
        # hub's last fetch, if it failed, and the tokens one
        gather() {
          {
            ${lib.optionalString (localHost != "") "${lib.getExe probed} || echo '{\"err\": \"failed\"}'"}
            cat ${dir}/hub.json 2>/dev/null || echo '{}'
            cat ${dir}/tokens.json 2>/dev/null || echo '{}'
          } | jq -cs --arg local ${lib.escapeShellArg localHost} --argjson names ${
            builtins.toJSON hubSections |> lib.escapeShellArg
          } '.[-2] as $hub
            | [if $local != "" then {name: $local} + .[0] else empty end]
              + [$names[] | {name: .} + $hub.sections[.] + ($hub | if .err then {err} else {} end)]
              + [{name: "tokens"} + .[-1]]'
        }
        color=
        [ ! -t 1 ] || color=color
        # cli.luau requires layout.luau next to it
        render() { gather | lune run ${./.}/cli.luau "$(tput cols)" $color; }
        case ''${1-} in
          --json) gather ;;
          watch)
            tput smcup
            trap 'tput rmcup' EXIT
            while out=$(render); do
              echo "$(tput -x clear)$out"
              sleep 1
            done
            ;;
          *) render ;;
        esac
      '';

  # centered; cx and cy are fractions of the output's logical size
  widget = {
    type = "anuramat/fleet-monitor:jobs";
    cx = 0.5;
    cy = 0.5;
    settings.font_size = 20;
  };
in
{
  home.packages = [ fleet ];

  systemd.user.services = {
    # standalone Home Manager doesn't know which host it's on
    fleet-push = lib.mkIf (localHost != "") {
      Unit.Description = "fleet monitor's section of this host, for the others";
      Service = {
        ExecStart = lib.getExe push;
        Restart = "always";
        RestartSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };
  }
  // (
    pollers
    |> map (p: {
      name = "fleet-poll-${p.name}";
      value = {
        Unit.Description = "fleet monitor's ${p.name} poller";
        Service = {
          ExecStart = "${lib.getExe poll} ${p.name} ${toString p.interval} ${lib.getExe p.cmd}";
          StateDirectory = "fleet";
          Restart = "always";
          RestartSec = 10;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
    |> lib.listToAttrs
  );

  # local plugins are scanned from here and activated by `plugins.enabled`
  xdg.dataFile = {
    "noctalia/plugins/fleet-monitor/plugin.toml".source =
      (pkgs.formats.toml { }).generate "plugin.toml"
        {
          id = "anuramat/fleet-monitor";
          name = "Fleet monitor";
          plugin_api = 23;
          desktop_widget = [
            {
              id = "jobs";
              entry = "widget.luau";
              # card size as fractions of the output's logical size, and the
              # font size, which the rest of the layout scales with (14 is
              # noctalia's default); unlike the widget box (`box_width`,
              # `box_height`), which scales the content to fit it, these keep
              # the font size fixed, and the content scrolls when it doesn't fit
              setting =
                lib.mapAttrsToList
                  (key: default: {
                    inherit key default;
                    type = if builtins.isFloat default then "float" else "int";
                    label_key = key;
                  })
                  {
                    width = 0.95;
                    height = 0.89;
                    font_size = 14;
                  };
            }
          ];
        };
    "noctalia/plugins/fleet-monitor/widget.luau".source = pkgs.replaceVars ./widget.luau {
      fleet = lib.getExe fleet;
    };
    "noctalia/plugins/fleet-monitor/layout.luau".source = ./layout.luau;
  };

  programs.noctalia.settings = {
    plugins.enabled = [ "anuramat/fleet-monitor" ];
    # without `output`, noctalia uses the first output instead of a
    # host-specific connector
    desktop_widgets.widget.fleet = widget;
    lockscreen_widgets.widget.fleet = widget;
  };
}
