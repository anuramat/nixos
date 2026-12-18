# notifies the user wherever they are: `notify [-t TITLE]`, the message on
# stdin, is a relay (../relay) whose handler shows it on this host, from
# where notify-forward routes it to the host the user is at, or the phone
{
  config,
  inputs,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.llama) host decisionPort;
  # bytes
  limit = 65536;
  handler = pkgs.writeShellApplication {
    name = "notify-handler";
    runtimeInputs = with pkgs; [
      coreutils
      libnotify
    ];
    text = ''
      # none from the sessions in the tab `spawned`, which other agents
      # started, see ../sessions
      ! ${lib.getExe config.lib.agents.sessions.spawned} "$RELAY_PID" || exit 0
      die() {
        echo "notify: $*" >&2
        exit 1
      }
      title=
      while getopts t: opt; do
        case $opt in
        t) title=$OPTARG ;;
        *) die 'usage: echo MESSAGE | notify [-t TITLE]' ;;
        esac
      done
      text=$(cat)
      [ -n "$text" ] || die 'nothing to send: empty stdin'
      (($(LC_ALL=C && echo "''${#text}") < ${toString limit})) || die 'the message must be under ${toString limit} bytes'
      # notify-send expands backslash escapes in the body; without a title,
      # the message is the summary; no app name, as notify-forward would put
      # it in front of the title
      if [ -n "$title" ]; then
        notify-send --app-name= -- "$title" "''${text//\\/\\\\}"
      else
        notify-send --app-name= -- "$text"
      fi
    '';
  };
in
{
  config = {
    lib.agents.notify = pkgs.writeShellApplication {
      name = "notify";
      runtimeInputs = [ config.lib.agents.relayClient ];
      text = ''exec relay-client notify 30 "$@"'';
    };
    home.packages = lib.mkIf (osConfig != null) [ config.lib.agents.notify ];
    agents.relays.notify = lib.getExe handler;
    agents.instructions.Environment.text = ''
      - If user asks you to "notify" them about something, `notify` command is implied. It is for alerts that need the user's attention now: it sends a notification to whichever machine the user is at, or to their phone. Usage: `echo 'text message' | notify`; the message must be under ${toString limit} bytes, with no attachments -- use `tgfy` for files.
    '';
    # `notifyHooks AGENT { dir, name }`: hook matcher groups, shared by claude
    # and codex, that notify with the title "AGENT(HOST:DIR:ID): NAME"; DIR is a
    # shell word and NAME an optional shell command, both with the hook's
    # input in $hook, and ID the session's, see ../sessions, left out without
    # one; unlike the agents' built-in notifications, they don't
    # depend on terminal focus:
    # - `ask JQ`: the body is JQ applied to the hook's input, cut to 500
    #   characters
    # - `stop`: for the Stop hook; the body is the turn's last message, and
    #   it only notifies if that message leaves the agent blocked on the user,
    #   as the decision model sees it (blocked.json, evaluated by
    #   eval/eval.py); a decision model that doesn't answer counts as blocked
    lib.agents.notifyHooks =
      agent:
      {
        dir,
        name ? "",
      }:
      let
        hook = guard: jqMessage: {
          hooks = [
            {
              command = # bash
                ''
                  hook=$(cat)
                  ${guard}
                  dir=${dir}
                  id=$(${config.lib.agents.sessions.id})
                  name=$(${name})
                  printf '%s' "$hook" | jq -r '(${jqMessage})[:500]' |
                    notify -t "${agent}($(uname -n):''${dir##*/}''${id:+:$id})''${name:+: $name}"
                '';
              type = "command";
            }
          ];
        };
      in
      {
        ask = hook "";
        stop = hook ''
          calm=$(printf '%s' "$hook" |
            jq --slurpfile q ${./blocked.json} '{state: .last_assistant_message, questions: {q: $q[0]}}' |
            curl -sSf --max-time 5 --json @- http://${host}:${toString decisionPort}/v1/systemone |
            jq '.answers.q.noul <= 0.5')
          [ "$calm" != true ] || exit 0
        '' ''.last_assistant_message // "turn complete"'';
      };
  };
}
