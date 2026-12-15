# the sandboxed agent sessions on a host (see ../sandbox.nix), for the fleet
# monitor and for the agents themselves: `agent-sessions`, a relay (see
# ../relay), prints the other sessions on the caller's host, a JSON object per
# line: `agent` (the wrapper), `cwd` (where it was started), and, for a
# session that reports its status to its zellij pane, `state` and
# `reported_ago_s`, the seconds since that report
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # prints the current user's sandboxed agent sessions and live zellij
  # sessions as
  # `session<TAB>PID<TAB>WRAPPER<TAB>CWD<TAB>SESSION<TAB>PANE<TAB>JSON` (the
  # zellij session and pane it was started in, empty outside zellij, and the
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
    # child, has the sandbox's filesystem as its root; PID is that copy's, the
    # one that a relay gets as RELAY_PID
    pgrep --ns $$ --nslist pid -u "$UID" -af '^agent-sandbox:' | while read -r pid name _; do
      init=$(pgrep -P "$pid" | head -1)
      printf 'session\t%s\t%s\t%s\t%s\t%s\n' "$init" "''${name#agent-sandbox:}" "$(readlink "/proc/$pid/cwd")" \
        "$(awk -v RS='\0' -F= '$1 == "ZELLIJ_SESSION_NAME" { s = $2 } $1 == "ZELLIJ_PANE_ID" { p = $2 }
          END { print s "\t" p }' "/proc/$pid/environ")" \
        "$(cat "/proc/$init/root${config.lib.agents.claudeStatusLine}" 2>/dev/null | tr -d '\n')"
    done
  '';

  client = pkgs.writeShellApplication {
    name = "agent-sessions";
    runtimeInputs = [ config.lib.agents.relayClient ];
    text = "exec relay-client agent-sessions 30";
  };
  handler = pkgs.writeShellApplication {
    name = "agent-sessions-handler";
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
      bash ${pkgs.writeText "agent-sessions-probe" probe} | jq -cnR -L ${./.} --arg self "$RELAY_PID" '
        include "sessions";
        [inputs | split("\t")] | sessions[] | select(.pid != $self)
        | {agent: .name, cwd}
          + (.status | if . then {state: (.state | ascii_downcase), reported_ago_s: (now - .updated_ms / 1000 | floor)} else {} end)'
    '';
  };
in
{
  # the probe, and the directory with its jq module, for jq's -L
  lib.agents.sessions = {
    inherit probe;
    jq = ./.;
  };

  home.packages = [ client ];
  agents.relays.agent-sessions = lib.getExe handler;
}
