# the fleet monitor: a view of the fleet's state (overlays/fleet), which every
# host's daemon has a replica of: each host publishes its own data (see
# home-modules/linux/fleet, agents/sessions, ../presence.nix), anuramat-root
# the uc3 hub's snapshot (nixos-configurations/anuramat-root/uc3), and the
# hosts with the AI agents their usage limits, below; `fleet-monitor --json`
# renders it as sections (sections.jq), and both the noctalia widget and
# `fleet-monitor` itself lay those out, with layout.luau; a section is a node
# with `name`, `at` (seconds since the epoch: the time of its data, shown as
# its age, for an offline host's and for the ones fetched every so often),
# `err` (the last fetch's error) and `offline` (the host isn't connected to
# the hub, which greys out the section):
#   NODE = { cells: [CELL], children: [NODE], key? }
#   CELL = { text, style?, width?, since? } | { since } | { until }
# a section's cells go to its header, after its name, and each child is a row,
# followed by its own children, indented; the widget can fold a node that has
# children, and remembers it by the node's `key`, by default its first cell's
# `text`, which has to be unique among its siblings; `style` is a noctalia
# color role (default on_surface), `width` the length in characters that
# `text` is wrapped at, unless it's the row's last cell, which is wrapped at
# the end of the row; `since` and `until` are seconds since the epoch,
# rendered relative to now, a `since` in place of the `{}` in its cell's
# `text`, if it has one
# the color roles, by their meaning in the monitor:
#   primary             title: section names, the projects with sessions
#                       that are working or blocked
#   outline             muted: metadata (times, battery, groups)
#                       and inactive states (offline hosts' sections)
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
  # unknown on standalone Home Manager, which has no daemon
  localHost = if osConfig == null then "" else osConfig.networking.hostName;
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

  # HOST/usage: {claude?, codex?}, each the provider's usage response, or
  # {error}, with `at`, the time of the fetch; the account is the same on
  # every host, so a provider is fetched only if no host's usage has it from
  # the last interval, about once per interval for the whole fleet, and only
  # with a fresh token: the CLIs' own access tokens are used, and left to the
  # CLIs to renew, so an expired one isn't sent
  interval = 300;
  usage =
    script "fleet-usage"
      (with pkgs; [
        coreutils
        curl
        fleet
        jq
      ])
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
        # the providers that some host has fetched lately; a run's ticks drift
        # by a few seconds from its last one
        fresh=$(fleet get '*/usage' | jq -c '[.[].value | objects | to_entries[] | select(.value.at > now - ${toString interval} + 30) | .key]')
        due() { jq -e --arg p "$1" 'index($p) | not' <<<"$fresh" >/dev/null; }
        claude=null codex=null
        creds=$CLAUDE_CONFIG_DIR/.credentials.json
        if due claude && jq -e '.claudeAiOauth.expiresAt > now * 1000' "$creds" >/dev/null; then
          claude=$(jq -r '"Authorization: Bearer \(.claudeAiOauth.accessToken)"' "$creds" |
            usage https://api.anthropic.com/api/oauth/usage -H 'anthropic-beta: oauth-2025-04-20')
        fi
        auth=$CODEX_HOME/auth.json
        # the expiry of a JWT, whose payload is base64url without padding
        if due codex && jq -e '.tokens.access_token | split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson | .exp > now' "$auth" >/dev/null; then
          codex=$(jq -r '.tokens | "Authorization: Bearer \(.access_token)\nChatGPT-Account-Id: \(.account_id)"' "$auth" |
            usage https://chatgpt.com/backend-api/wham/usage)
        fi
        jq -nc --argjson claude "$claude" --argjson codex "$codex" \
          '{$claude, $codex} | map_values(select(.) | . + {at: (now | floor)})'
      '';

  # usage: fleet-monitor [--json | watch]
  # prints the sections, laid out like the widget does, in the terminal's
  # width (`COLUMNS=N fleet-monitor` for another one); `watch` keeps
  # redrawing them, every second
  monitor =
    script "fleet-monitor"
      (with pkgs; [
        coreutils
        fleet
        jq
        lune
        ncurses
      ])
      ''
        sections() {
          # the error of this host's connection to the hub, if it's cut off
          cut=$(fleet status | jq -r 'if .connected then "" else "cut off from the hub: \(.error // "connecting")" end')
          fleet get | jq -c -L ${./.} -L ${config.lib.agents.sessions.jq} -f ${./sections.jq} \
            --argjson hosts ${
              [ localHost ] ++ (lib.attrNames inputs.self.hosts |> lib.remove localHost)
              |> lib.remove ""
              |> builtins.toJSON
              |> lib.escapeShellArg
            } \
            --arg cut "$cut" --arg uc3 ${inputs.self.consts.uc3.hub.host}
        }
        color=
        [ ! -t 1 ] || color=color
        # cli.luau requires layout.luau next to it
        render() { sections | lune run ${./.}/cli.luau "$(tput cols)" $color; }
        case ''${1-} in
          --json) sections ;;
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
  home.packages = [ monitor ];

  fleet.publishers.usage = {
    command = lib.getExe usage;
    inherit interval;
  };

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
      monitor = lib.getExe monitor;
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
