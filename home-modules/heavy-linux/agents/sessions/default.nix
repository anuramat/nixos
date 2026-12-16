# the sandboxed agent sessions on a host (see ../sandbox.nix), for the fleet
# monitor and for the agents themselves, through a relay (see ../relay):
# - `agent-sessions` prints the other sessions started in the caller's
#   directory, and `agent-sessions --global` the ones on its host, a JSON
#   object per line: `id`, `agent` (the wrapper), `cwd` (where it was
#   started), and, for a session that reports its status to its zellij pane,
#   `state` and `reported_ago_s`, the seconds since that report
# - `agent-send ID` sends the message on its stdin to the session with that
#   id started in the caller's directory, if it's running, and `agent-send
#   --project=NAME ID` to the one started in a directory with that name
# - the sessions started in the same directory share a lock on it, for the
#   one that changes its working tree, as each works in a git worktree of its
#   own by default (see ../instructions.nix): `agent-lock` takes it for the
#   caller's session, once no other one holds it without being known to be
#   idle, until the end of its turn
# - Alt s in zellij opens a picker of the sessions, with a live preview of
#   the pane of each, and focuses the pane of the chosen one
# a session's id is the start of the sha256 of the agent's own session id, so
# it survives a restart that resumes the conversation, and it only tells apart
# the sessions started in a directory; the agent's hooks (`withHooks`) report
# the agent's id, tell the
# agent the session's, which it names its worktrees after, and deliver the
# messages: after a tool call, at the end of a turn, which then
# goes on, and with the user's prompt; claude's `waiter` hook also wakes an
# idle session with them, and a codex that isn't in the middle of a turn
# gets them queued instead (`codex queue`), which wakes it with them as a
# prompt; the rest goes through the session's
# directory, `$XDG_RUNTIME_DIR/agent-sessions/PID`, bound into its sandbox as
# AGENT_SESSION_DIR: `id`, the agent's session id, `ssh_config`, which names
# the session to the ssh servers that take it (see ../sandbox.nix), `inbox`,
# a file per
# message, `lock`, which the holder of its directory's lock has, last touched
# when it last took it, and `idle`, of a session between the end of a turn and
# its next prompt; an interrupted turn doesn't count: codex holds what's
# queued after one until that prompt
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # bash, for a command substitution: prints the id of the session whose
  # directory is DIR, a word, if it has one; ../relay/receiver.py has its own
  idOf = dir: "[ ! -s ${dir}/id ] || sha256sum <${dir}/id | cut -c1-4";

  # bash, for a command substitution: prints the session that it runs in, if
  # it's in one, as HOST:PROJECT:ID; its project is the directory that its
  # sandbox, pid 1 there, was started in
  address = ''id=$(${idOf ''"''${AGENT_SESSION_DIR-}"''}); [ -z "$id" ] || echo "$(uname -n):$(basename "$(readlink /proc/1/cwd)"):$id"'';

  # prints the current user's sandboxed agent sessions and live zellij
  # sessions as
  # `session<TAB>PID<TAB>ID<TAB>WRAPPER<TAB>CWD<TAB>SESSION<TAB>PANE<TAB>LOCK<TAB>JSON`
  # (its id, empty until the agent reports its own, the zellij
  # session and pane it was started in, empty outside zellij, `lock` if it
  # holds the lock of its directory, and the last input of claude's status line,
  # see ../frontends/claude.nix, empty without one),
  # `zellij<TAB>SESSION<TAB>CLIENTS` and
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
      dir=''${XDG_RUNTIME_DIR:-/run/user/$UID}/agent-sessions/$pid
      printf 'session\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$(${idOf ''"$dir"''})" \
        "''${name#agent-sandbox:}" "$(readlink "/proc/$pid/cwd")" \
        "$(awk -v RS='\0' -F= '$1 == "ZELLIJ_SESSION_NAME" { s = $2 } $1 == "ZELLIJ_PANE_ID" { p = $2 }
          END { print s "\t" p }' "/proc/$pid/environ")" \
        "$(ls "$dir" | grep -x lock)" \
        "$(cat "/proc/$(pgrep -P "$pid" | head -1)/root${config.lib.agents.claudeStatusLine}" 2>/dev/null | tr -d '\n')"
    done
  '';

  # prints the sessions, as sessions.jq has them
  list = pkgs.writeShellApplication {
    name = "agent-sessions-list";
    runtimeInputs = with pkgs; [
      bash
      config.programs.zellij.package
      coreutils
      gawk
      gnugrep
      jq
      procps
    ];
    # a bash of its own, as the probe is written for one without errexit and
    # pipefail: its pipelines fail on a host without zellij sessions
    text = ''
      bash ${pkgs.writeText "agent-sessions-probe" probe} |
        jq -cnR -L ${./.} 'include "sessions"; [inputs | split("\t")] | sessions'
    '';
  };

  # for a zellij keybind that runs it in the background: an fzf picker, in a
  # floating pane of its own, of the sessions in zellij panes, each with its
  # project, id, wrapper, state and title, and a live
  # preview of its pane; the pane of the chosen one gets the focus
  picker = pkgs.writeShellApplication {
    name = "agent-pick";
    inherit (config.lib.shellcheck) excludeShellChecks;
    runtimeInputs = with pkgs; [
      config.programs.zellij.package
      coreutils
      fzf
      jq
      util-linux
    ];
    text = ''
      # the last field, which `column` doesn't pad, is the pane: SESSION:PANE
      choice=$(${lib.getExe list} |
        jq -r '.[] | select(.pane | test(":[0-9]+$"))
          | [.project, .id // "", .name, (.status.state // "" | ascii_downcase), .line.session_name // "", .pane] | @tsv' |
        column -t -s $'\t' |
        fzf --popup center,90%,90% --no-multi --with-nth ..-2 --preview-window down,80%,follow --preview 'p={-1}
          while :; do
            printf "\033[2J"
            zellij -s "''${p%:*}" action dump-screen -a -p "terminal_''${p##*:}"
            sleep 1
          done') || exit 0
      pane=''${choice##* }
      session=''${pane%:*} id=terminal_''${pane##*:}
      # switching to the current session does nothing
      if [ "$session" = "$ZELLIJ_SESSION_NAME" ]; then
        zellij action focus-pane-id "$id"
      else
        zellij action switch-session "$session" --pane-id "$id"
      fi
    '';
  };

  # ARGS: the seconds that bound the wait for the handler, and its arguments
  client =
    name: args:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [ config.lib.agents.relayClient ];
      text = "exec relay-client agent-sessions ${args}";
    };
  # `list` prints the sessions started in the caller's directory, and `list
  # --global` all of them; `send [--project=NAME] ID` sends the message on
  # stdin; `id` prints the id of the caller, a session; `lock` takes the lock
  # of the caller's directory for the caller, a session, once it's free, and
  # prints what it has to hear about that
  handler = pkgs.writeShellApplication {
    name = "agent-sessions-handler";
    inherit (config.lib.shellcheck) excludeShellChecks;
    runtimeInputs = with pkgs; [
      coreutils
      jq
    ];
    text = ''
      die() {
        echo "agent-send: $*" >&2
        exit 1
      }
      sessions=$(${lib.getExe list})
      # jq over the sessions, with the caller's pid in $self
      query() { jq -r --arg self "$RELAY_PID" --arg cwd "$cwd" "$@" <<<"$sessions"; }
      # the directory that the caller, a session, was started in, or else
      # the one that it's in
      cwd=$RELAY_CWD
      cwd=$(query 'map(select(.pid == $self))[0].cwd // $cwd')
      case $1 in
      list)
        query -c --arg scope "''${2-}" '.[] | select(.pid != $self and ($scope == "--global" or .cwd == $cwd))
          | {id, agent: .name, cwd}
          + (.status | if . then {state: (.state | ascii_downcase), reported_ago_s: (now - .updated_ms / 1000 | floor)} else {} end)'
        ;;
      send)
        message=$(head -c 4097)
        project=
        [[ ''${2-} != --project=* ]] || {
          project=''${2#*=}
          shift
        }
        { [ $# = 2 ] && [ -n "$message" ] && [ ''${#message} -le 4096 ]; } ||
          die 'usage: echo MESSAGE | agent-send [--project=NAME] ID, with at most 4096 characters of MESSAGE'
        read -r to agent < <(query --arg id "$2" --arg project "$project" '
          map(select(.pid != $self and .id == $id and (if $project == "" then .cwd == $cwd else .project == $project end)))
          | select(length == 1)[0] | "\(.pid) \(.name)"') || :
        [ -n "''${to-}" ] ||
          die "no running session in ''${project:-this directory} has the id $2, or more than one does"
        # an unsandboxed caller isn't a session
        from=$(query --arg caller "$RELAY_CALLER" '
          map(select(.pid == $self))[0] // {name: $caller, cwd: $cwd}
          | [(.id | select(.) | "from=\"\(.)\""), "agent=\"\(.name)\"", "cwd=\"\(.cwd)\""] | join(" ")')
        dir=$XDG_RUNTIME_DIR/agent-sessions/$to
        message=$(printf '<agent-message %s>\n%s\n</agent-message>' "$from" "$message")
        # the hook at the end of a turn takes the messages or marks the
        # session idle under the same lock, so that none is left behind; no
        # hook wakes a codex
        exec 9<"$dir/inbox"
        flock 9
        if [ "$agent" = codex ] && [ -e "$dir/idle" ]; then
          CODEX_HOME=${config.home.sessionVariables.CODEX_HOME} ${lib.getExe pkgs.codex} queue \
            --thread "$(<"$dir/id")" --message "$message" >/dev/null
        else
          # moved into the inbox whole; the names sort by time
          file=$(mktemp -p "$dir" "$(date +%s%N).XXXX")
          echo "$message" >"$file"
          mv "$file" "$dir/inbox"
        fi
        ;;
      id)
        query '.[] | select(.pid == $self).id'
        ;;
      lock)
        runtime=$XDG_RUNTIME_DIR/agent-sessions
        exec 9<"$runtime"
        from=
        while
          # calls can come at once
          flock 9
          holder=
          # the other sessions started in the caller's directory, each with the
          # time of its last report, if that's of a state other than working or
          # blocked
          while read -r pid id idle_ms; do
            lock=$runtime/$pid/lock
            [ -e "$lock" ] || continue
            # the holder keeps it unless it has reported such a state since it
            # last took it: an older report is from before the turn that it
            # took it for
            if ((idle_ms < $(date -r "$lock" +%s%3N))); then
              holder=$id
            else
              rm "$lock"
              from=$id
            fi
          done < <(query '.[] | select(.pid != $self and .cwd == $cwd)
            | "\(.pid) \(.id) \(.status | if . and (.state | IN("Working", "Blocked") | not) then .updated_ms else 0 end)"')
          [ -n "$holder" ]
        do
          flock -u 9
          [ -n "''${waiting-}" ] || echo "The repo is busy: the session $holder holds its lock. Waiting for it." >&2
          waiting=1
          sleep 5
          sessions=$(${lib.getExe list})
        done
        touch "$runtime/$RELAY_PID/lock"
        echo "You hold the lock of the repo until the end of your turn''${from:+; it was taken from the idle session $from, whose uncommitted changes may still be in the working tree}."
        ;;
      esac
    '';
  };

  # jq: the hook output that adds the message in `.` to the agent's context on
  # EVENT, a jq expression, and shows it to the user, see the option
  context =
    event:
    "{${lib.optionalString config.agents.showHookMessages "systemMessage: ., "}hookSpecificOutput: {hookEventName: ${event}, additionalContext: .}}";

  # `agent-session-hook EVENT`, run by the agent's hooks with their input on
  # stdin; `agent-session-hook wait` is the waiter: it exits with 2 and the
  # messages on stderr once there are some
  hook = pkgs.writeShellApplication {
    name = "agent-session-hook";
    runtimeInputs = with pkgs; [
      config.lib.agents.relayClient
      coreutils
      inotify-tools
      jq
      util-linux
    ];
    text = ''
      dir=''${AGENT_SESSION_DIR-}
      # unsandboxed
      [ -n "$dir" ] || exit 0
      # prints the messages, and removes them, or, without any at the end of
      # a turn, marks the session idle, see the handler, and releases its
      # lock; tool calls can run in parallel, and so do their hooks
      take() (
        exec 9<"$dir/inbox"
        flock 9
        shopt -s nullglob
        files=("$dir"/inbox/*)
        if ((''${#files[@]})); then
          cat "''${files[@]}"
          rm "''${files[@]}"
        elif [ "''${1-}" = Stop ]; then
          touch "$dir/idle"
          rm -f "$dir/lock"
        fi
      )
      case $1 in
      SessionStart)
        jq -r .session_id >"$dir/id"
        address=$(${address})
        # a name with anything else in it wouldn't get through
        echo "SetEnv AGENT_SESSION=''${address//[^A-Za-z0-9_.:-]/_}" >"$dir/ssh_config"
        relay-client agent-sessions 30 id |
          jq -R '"Your session is \(.)." | ${context ''"SessionStart"''}'
        ;;
      wait)
        # `claude -p` would wait for it instead of exiting
        [ "''${CLAUDE_CODE_ENTRYPOINT-}" = cli ] || exit 0
        # one per session
        exec 8>"$dir/waiter"
        flock -n 8 || exit 0
        # a message that comes in before the watch is found by the next round
        until messages=$(take) && [ -n "$messages" ]; do
          inotifywait -qq -t 60 -e moved_to "$dir/inbox" || :
        done
        echo "$messages" >&2
        exit 2
        ;;
      *)
        # a prompt starts a turn
        [ "$1" != UserPromptSubmit ] || rm -f "$dir/idle"
        [ -n "$(ls "$dir/inbox")" ] || [ "$1" = Stop ] || exit 0
        # a subagent leaves them to the main thread
        jq -e '.agent_id | not' >/dev/null || exit 0
        messages=$(take "$1")
        [ -n "$messages" ] || exit 0
        jq -n --arg event "$1" --arg messages "$messages" '$messages | if $event == "Stop"
          then {decision: "block", reason: .}
          else ${context "$event"} end'
        ;;
      esac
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
  options.agents.showHookMessages = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      whether the messages that the hooks add to an agent's context (its
      session's id, the ones from other sessions) are also shown to the user,
      as warnings in the agent's interface; either way, the agents show the
      ones that come at the end of a turn, and claude shows only a notice,
      without the contents, of the ones that its waiter takes
    '';
  };

  config = {
    lib.agents.sessions = {
      # the probe, and the directory with its jq module, for jq's -L
      inherit probe;
      jq = ./.;
      # bash, for a command substitution: prints the id of the session that
      # it runs in, if it's in one
      id = idOf ''"''${AGENT_SESSION_DIR-}"'';
      inherit address;
      # for claude's SessionStart and Stop, which start it again once it has
      # exited: a matcher group that wakes an idle session with its messages;
      # the timeout, which it's killed at, is the longest that a timer
      # takes, 2^31 ms, or 24.8 days: bun fires a longer one at once;
      # rewakeSummary and rewakeMessage, undocumented fields, are what the
      # user sees and what the messages are prefixed with for the model,
      # instead of "Stop hook feedback"; the user sees only the summary, not
      # the messages, and that's accepted: claude takes a summary from the
      # hook only for plugins of Anthropic's own marketplaces, and the
      # alternative, showing them from the next regular hook, comes too late
      waiter.hooks = [
        {
          command = "${lib.getExe hook} wait";
          type = "command";
          asyncRewake = true;
          timeout = 2147483;
          rewakeSummary = "Message from another agent";
          rewakeMessage = "Message from another agent:";
        }
      ];
      # an agent's hooks (event -> matcher groups, as claude and codex take
      # them), plus the ones that sessions need
      withHooks =
        agentHooks:
        lib.zipAttrsWith (_: lib.concatLists) [
          agentHooks
          hooks
        ];
    };

    home.packages = [
      (client "agent-sessions" ''30 list "$@"'')
      (client "agent-send" ''30 send "$@"'')
      # without a bound, as it waits for the lock
      (client "agent-lock" "0 lock")
    ];
    agents.relays.agent-sessions = lib.getExe handler;
    zellij.lockedBinds."Alt s" = ''Run "${lib.getExe picker}" { background true; }'';
  };
}
