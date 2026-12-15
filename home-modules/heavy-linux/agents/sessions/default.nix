# the sandboxed agent sessions on a host (see ../sandbox.nix), for the fleet
# monitor and for the agents themselves, through a relay (see ../relay):
# - `agent-sessions` prints the other sessions on the caller's host, a JSON
#   object per line: `id`, `agent` (the wrapper), `cwd` (where it was
#   started), and, for a session that reports its status to its zellij pane,
#   `state` and `reported_ago_s`, the seconds since that report
# - `agent-send ID` sends the message on its stdin to the session with that
#   id, if it's running
# a session's id is PROJECT-HASH: the name of its `cwd` and the start of the
# sha256 of the agent's own session id, so it survives a restart that resumes
# the conversation; the agent's hooks (`withHooks`) report that id, and
# deliver the messages: after a tool call, at the end of a turn, which then
# goes on, and with the user's prompt; both go through the session's
# directory, `$XDG_RUNTIME_DIR/agent-sessions/PID`, bound into its sandbox as
# AGENT_SESSION_DIR: `id`, the agent's session id, and `inbox`, a file per
# message
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # prints the current user's sandboxed agent sessions and live zellij
  # sessions as
  # `session<TAB>PID<TAB>HASH<TAB>WRAPPER<TAB>CWD<TAB>SESSION<TAB>PANE<TAB>JSON`
  # (the hash of its id, empty until the agent reports its own, the zellij
  # session and pane it was started in, empty outside zellij, and the
  # last input of claude's status line, see ../frontends/claude.nix, empty
  # without one), `zellij<TAB>SESSION<TAB>CLIENTS` and
  # `panes<TAB>SESSION<TAB>JSON` (the output of `zellij action list-panes
  # -j`), which sessions.jq parses; plain bash, without store paths, since the
  # fleet monitor also runs it on other hosts, over ssh
  probe = ''
    # zellij sessions, minus the exited (resurrectable) ones; a hung session
    # would block the script, and over ssh nothing kills it once the poll gives up
    timeout 5 zellij list-sessions -n 2>/dev/null | grep -v EXITED | while read -r s _; do
      printf 'zellij\t%s\t%s\n' "$s" "$(timeout 5 zellij -s "$s" action list-clients | tail -n +2 | wc -l)"
      # with what the programs in the panes report about themselves (OSC 7501)
      printf 'panes\t%s\t%s\n' "$s" "$(timeout 5 zellij -s "$s" action list-panes -j | tr -d '\n')"
    done
    # agents started through the sandbox wrapper, see ../sandbox.nix; with
    # --unshare-pid, bwrap forks a copy of itself as pid 1 of the new namespace,
    # so only processes in our pid namespace count, and that copy, its only
    # child, has the sandbox's filesystem as its root
    pgrep --ns $$ --nslist pid -u "$UID" -af '^agent-sandbox:' | while read -r pid name _; do
      id=''${XDG_RUNTIME_DIR:-/run/user/$UID}/agent-sessions/$pid/id
      printf 'session\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$([ ! -s "$id" ] || sha256sum <"$id" | cut -c1-4)" \
        "''${name#agent-sandbox:}" "$(readlink "/proc/$pid/cwd")" \
        "$(awk -v RS='\0' -F= '$1 == "ZELLIJ_SESSION_NAME" { s = $2 } $1 == "ZELLIJ_PANE_ID" { p = $2 }
          END { print s "\t" p }' "/proc/$pid/environ")" \
        "$(cat "/proc/$(pgrep -P "$pid" | head -1)/root${config.lib.agents.claudeStatusLine}" 2>/dev/null | tr -d '\n')"
    done
  '';

  client =
    name: args:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [ config.lib.agents.relayClient ];
      text = "exec relay-client agent-sessions 30 ${args}";
    };
  # without arguments, lists the sessions; `send ID` sends the message on stdin
  handler = pkgs.writeShellApplication {
    name = "agent-sessions-handler";
    inherit (config.lib.shellcheck) excludeShellChecks;
    runtimeInputs = with pkgs; [
      bash
      config.programs.zellij.package
      coreutils
      gawk
      gnugrep
      jq
      procps
    ];
    text = ''
      die() {
        echo "agent-send: $*" >&2
        exit 1
      }
      # a bash of its own, as the probe is written for one without errexit and
      # pipefail: its pipelines fail on a host without zellij sessions
      sessions=$(bash ${pkgs.writeText "agent-sessions-probe" probe} |
        jq -cnR -L ${./.} 'include "sessions"; [inputs | split("\t")] | sessions')
      # jq over the sessions, with the caller's pid in $self
      query() { jq -r --arg self "$RELAY_PID" "$@" <<<"$sessions"; }
      case ''${1-} in
      "")
        query -c '.[] | select(.pid != $self) | {id, agent: .name, cwd}
          + (.status | if . then {state: (.state | ascii_downcase), reported_ago_s: (now - .updated_ms / 1000 | floor)} else {} end)'
        ;;
      send)
        message=$(head -c 4097)
        { [ $# = 2 ] && [ -n "$message" ] && [ ''${#message} -le 4096 ]; } ||
          die 'usage: echo MESSAGE | agent-send ID, with at most 4096 characters of MESSAGE'
        to=$(query --arg id "$2" 'map(select(.pid != $self and .id == $id).pid) | select(length == 1)[0]')
        [ -n "$to" ] || die "no running session has the id $2, or more than one does"
        # an unsandboxed caller isn't a session
        from=$(query --arg caller "$RELAY_CALLER" --arg cwd "$RELAY_CWD" '
          map(select(.pid == $self))[0] // {name: $caller, cwd: $cwd}
          | [(.id | select(.) | "from=\"\(.)\""), "agent=\"\(.name)\"", "cwd=\"\(.cwd)\""] | join(" ")')
        dir=$XDG_RUNTIME_DIR/agent-sessions/$to
        # moved into the inbox whole; the names sort by time
        file=$(mktemp -p "$dir" "$(date +%s%N).XXXX")
        printf '<agent-message %s>\n%s\n</agent-message>\n' "$from" "$message" >"$file"
        mv "$file" "$dir/inbox"
        ;;
      esac
    '';
  };

  # `agent-session-hook EVENT`, run by the agent's hooks with their input on
  # stdin
  hook = pkgs.writeShellApplication {
    name = "agent-session-hook";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      util-linux
    ];
    text = ''
      dir=''${AGENT_SESSION_DIR-}
      # unsandboxed
      [ -n "$dir" ] || exit 0
      if [ "$1" = SessionStart ]; then
        jq -r .session_id >"$dir/id"
        exit
      fi
      # tool calls can run in parallel, and so do their hooks
      exec 9<"$dir/inbox"
      flock 9
      shopt -s nullglob
      messages=("$dir"/inbox/*)
      # a subagent leaves them to the main thread
      if ((''${#messages[@]})) && jq -e '.agent_id | not' >/dev/null; then
        jq -n --arg event "$1" --arg messages "$(cat "''${messages[@]}")" 'if $event == "Stop"
          then {decision: "block", reason: $messages}
          else {hookSpecificOutput: {hookEventName: $event, additionalContext: $messages}} end'
        rm "''${messages[@]}"
      fi
    '';
  };
  hooks =
    lib.genAttrs
      [
        "SessionStart"
        "PostToolUse"
        "UserPromptSubmit"
        "Stop"
      ]
      (event: [
        {
          hooks = [
            {
              command = "${lib.getExe hook} ${event}";
              type = "command";
            }
          ];
        }
      ]);
in
{
  lib.agents.sessions = {
    # the probe, and the directory with its jq module, for jq's -L
    inherit probe;
    jq = ./.;
    # an agent's hooks (event -> matcher groups, as claude and codex take
    # them), plus the ones that sessions need
    withHooks =
      agentHooks:
      lib.zipAttrsWith (_: lib.concatLists) [
        agentHooks
        hooks
      ];
  };

  # `busyHook DIR`: a matcher group for the UserPromptSubmit hook, shared by
  # claude and codex, which add its output to the prompt: says that the repo
  # is busy if another session started in DIR is in the middle of a turn; DIR
  # is a shell word, with the hook's input in $hook
  lib.agents.busyHook = dir: {
    hooks = [
      {
        command = # bash
          ''
            hook=$(cat)
            agent-sessions | jq -rn --arg dir ${dir} '
              select(any(inputs; .cwd == $dir and (.state | IN("working", "blocked"))))
              | "The repo is busy: another agent session, started in the same directory, is in the middle of a turn."'
          '';
        type = "command";
      }
    ];
  };

  home.packages = [
    (client "agent-sessions" "")
    (client "agent-send" ''send "$@"'')
  ];
  agents.relays.agent-sessions = lib.getExe handler;
}
