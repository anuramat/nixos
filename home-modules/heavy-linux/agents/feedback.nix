# out-of-band channel for agents to report problems with their environment
# (stale or unclear instructions, sandbox limitations, ...), to be fixed later
# in this repo; read with `journalctl -t agent-feedback`; each report starts
# with a random ID; to mark one resolved, report `resolved ID: ...`, then
# `journalctl -t agent-feedback -g ID` shows both
{ pkgs, ... }:
let
  feedback =
    pkgs.writers.writePython3Bin "agent-feedback"
      {
        libraries = [ pkgs.python3Packages.systemd-python ];
      }
      ''
        import os
        import secrets
        import subprocess
        import sys
        from systemd import journal

        # the running system's revision, to tell stale reports from fixed ones
        rev = subprocess.run(
            ["nixos-version", "--configuration-revision"],
            capture_output=True,
            text=True,
        ).stdout.strip()
        journal.send(
            f"[{secrets.token_hex(4)}] [{os.getcwd()} @ {rev}] "
            f"{sys.stdin.read().strip()}",
            SYSLOG_IDENTIFIER="agent-feedback",
        )
      '';
in
{
  home.packages = [ feedback ];
  agents.instructions."Environment feedback" = {
    order = 80;
    text = ''
      When your environment doesn't match your instructions -- an
      instruction is stale, wrong, or ambiguous enough that you had to
      guess; a documented tool is missing or behaves differently; a
      sandbox limitation needs a workaround -- you SHOULD report it once
      you've figured out what's actually true, so that the user can fix it
      later:

      ```sh
      agent-feedback <<'EOF'
      Instructions say X, but actually Y (/etc/nixos/path/to/file.nix:42);
      the "Section" section should say Y.
      EOF
      ```

      Say what you expected, what turned out to be true, how you found out,
      and what should change. The time, host, current directory, and
      configuration revision are recorded automatically. This is only for
      problems with your environment, not with the project you're working
      on, and it doesn't replace telling the user what matters for the
      current task.
    '';
  };
  navi.cheats.agents = ''
    # reports from agents about their environment
    journalctl -t agent-feedback

    # a report from an agent, and its resolution
    journalctl -t agent-feedback -g <id>

    $ id: journalctl -t agent-feedback -o cat | sed -nE 's/^\[([0-9a-f]{8})\] /\1  /p' --- --column 1
  '';
  # a socket accepts messages through a read-only bind
  agents.sandbox.roDirs = [ "/run/systemd/journal/socket" ];
}
