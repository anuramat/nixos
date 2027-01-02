# notifies the user wherever they are: `notify [-t TITLE]`, the message on
# stdin, is a relay (../relay) whose handler shows it on this host, from
# where notify-forward routes it to the host the user is at, or the phone; and
# the hooks that notify of a session that is blocked on the user, and list it
# as such for the fleet monitor's watchapp
{
  config,
  inputs,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  inherit (config.lib) agents;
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

  # `agent-blocker < MESSAGE`: what the agent needs from the user after
  # MESSAGE, the last one of its turn, as JSON, null if nothing; evaluated by
  # eval/eval.py
  blocker = pkgs.writeShellApplication {
    name = "agent-blocker";
    text = ''
      exec ${lib.getExe agents.haiku} "$(<${./blocker.txt})" '{"type": ["string", "null"]}'
    '';
  };

  # `agent-blocked EVENT DIR NAME`, run by the hooks below with their input on
  # stdin, in the session NAME, started in DIR
  blocked = pkgs.writeShellApplication {
    name = "agent-blocked";
    runtimeInputs = with pkgs; [
      agents.notify
      coreutils
      curl
      jq
    ];
    text = ''
      dir=$2 name=$3
      # empty if unsandboxed
      session=''${AGENT_SESSION_DIR-}
      hook=$(cat)
      # alert SUMMARY [TEXT]: lists the session as blocked, see ../sessions,
      # and notifies
      alert() {
        local title=$1 text=''${2-}
        [ -z "$session" ] || printf '%s' "$title" >"$session/blocker"
        # one that's too long for a title goes to the body whole
        if ((''${#title} > 100)); then
          text=$title$'\n'$text
          title=''${title:0:97}...
        fi
        id=$(${agents.sessions.id})
        printf '%s\n%s' "''${dir##*/}''${id:+:$id} on $(uname -n)''${name:+, $name}" "$text" | notify -t "$title"
      }
      # with the message on stdin; a decision model that doesn't answer counts
      # as a yes
      blocked() {
        ! jq -Rs --slurpfile q ${./blocked.json} '{state: ., questions: {q: $q[0]}}' |
          curl -sSf --max-time 5 --json @- http://${host}:${toString decisionPort}/v1/systemone |
          jq -e '.answers.q.noul <= 0.5' >/dev/null
      }
      case $1 in
      ask) alert "$(jq -r 'if .tool_name == "ExitPlanMode" then "plan ready" else .tool_input.questions[0].question end' <<<"$hook")" ;;
      answered) rm -f "$session/blocker" ;;
      stop)
        message=$(jq -r '.last_assistant_message // "turn complete"' <<<"$hook")
        rm -f "$session/blocker"
        blocked <<<"$message" || exit 0
        # without a summary, the last line with text
        summary=$(timeout 15 ${lib.getExe blocker} <<<"$message") ||
          summary=$(jq -Rs 'split("\n") | map(select(test("\\p{L}"))) | last' <<<"$message")
        [ "$summary" != null ] || exit 0
        # the user has replied, or a message has come in the meantime
        [ -z "$session" ] || [ -e "$session/idle" ] || exit 0
        alert "$(jq -r . <<<"$summary")" "$(jq -Rrs 'rtrimstr("\n") | if length > 500 then "..." + .[-500:] else . end' <<<"$message")"
        ;;
      esac
    '';
  };
in
{
  config = {
    home.packages = lib.mkIf (osConfig != null) [ config.lib.agents.notify ];
    agents.relays.notify = lib.getExe handler;
    agents.instructions.Environment.text = ''
      - If user asks you to "notify" them about something, `notify` command is implied. It is for alerts that need the user's attention now: it sends a notification to whichever machine the user is at, or to their phone. Usage: `echo 'text message' | notify`; the message must be under ${toString limit} bytes, with no attachments -- use `tgfy` for files.
    '';
    lib.agents = {
      notify = pkgs.writeShellApplication {
        name = "notify";
        runtimeInputs = [ config.lib.agents.relayClient ];
        text = ''exec relay-client notify 30 "$@"'';
      };
      inherit blocker;
      # `notifyHooks { dir, name }`: hook matcher groups, shared by claude and
      # codex, for the session's blockers, what it needs from the user before it
      # can go on: each is kept in the session's directory as `blocker`, see
      # ../sessions, and the user is notified of it, in the title, with the
      # session, `DIR:ID on HOST, NAME`, in the body; DIR is a shell word and NAME
      # an optional shell command, both with the hook's input in $hook, and ID the
      # session's, see ../sessions, left out without one; unlike the agents'
      # built-in notifications, they don't depend on terminal focus:
      # - `ask`: for PreToolUse of the tool that asks the user; the blocker is
      #   its first question
      # - `answered`: for PostToolUse of that tool; the blocker is gone
      # - `stop`: for the Stop hook, in the background; the blocker is haiku's
      #   summary of what the turn's last message needs from the user
      #   (blocker.txt), and the end of the message goes to the body; there's
      #   none if either the decision model (blocked.json), which spares most
      #   turns the call to haiku, or haiku sees none, both evaluated by
      #   eval/eval.py; one that doesn't answer counts as seeing one
      notifyHooks =
        {
          dir,
          name ? "",
        }:
        lib.genAttrs [ "ask" "answered" "stop" ] (event: {
          hooks = [
            {
              command = # bash
                ''
                  hook=$(cat)
                  name=$(${name})
                  printf '%s' "$hook" | ${lib.getExe blocked} ${event} ${dir} "$name"${
                    # the agents wait for whatever holds the hook's output
                    lib.optionalString (event == "stop") " >/dev/null 2>&1 &"
                  }
                '';
              type = "command";
            }
          ];
        });
    };
  };
}
