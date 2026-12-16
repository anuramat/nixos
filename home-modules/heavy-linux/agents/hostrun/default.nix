# a relay (see ../relay) that lets sandboxed agents ask to run a command
# outside the sandbox: the request's description is sent as a notification,
# wherever the user is (`notify`); it's answered in a review of the full
# request, which an agent started in a zellij pane gets in a floating pane in
# that pane's tab; `hostrun-review` answers the host's pending requests from
# any terminal instead, e.g. over ssh; once approved, the command
# runs as the user on the agent's host, in the agent's cwd, or with -h, over
# ssh on another host, in the user's home there, straight on the agent's
# stdout and stderr, and its exit status is passed back; an agent
# that hangs up withdraws the request, or stops the command; requests and
# outcomes are logged on the agent's host: `journalctl --user -u 'hostrun@*'`;
# with -r, the command runs as root, through sudo, with the password typed in
# the review, which travels with the answer and is never stored;
# the review also shows the decision model's verdicts on whether the command
# can destroy data in $HOME or on other disks (questions.json, evaluated by
# eval/eval.py)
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

  client = pkgs.writeShellApplication {
    name = "hostrun";
    runtimeInputs = [ config.lib.agents.relayClient ];
    # -f sends FILE's content, read here, so that the prompt shows all of it,
    # and the host runs what was approved, even if FILE changes or exists only
    # in the sandbox
    text = ''
      usage() {
        echo 'usage: hostrun -d DESCRIPTION [-h HOST] [-r] {-c CMD | -f FILE}' >&2
        exit 2
      }
      desc="" host="" root="" cmd="" # host: this one
      while getopts d:h:rc:f: opt; do
        case $opt in
          d) desc=$OPTARG ;;
          h) host=$OPTARG ;;
          r) root=1 ;;
          c) cmd=$OPTARG ;;
          f) cmd=$(<"$OPTARG") ;;
          *) usage ;;
        esac
      done
      if [ -z "$desc" ] || [ -z "$cmd" ] || [ "$OPTIND" -le "$#" ]; then usage; fi
      exec relay-client hostrun 0 "$desc" "$host" "$root" "$cmd"
    '';
  };
  handler = pkgs.writers.writePython3Bin "hostrun-handler" {
    libraries = [ pkgs.python3Packages.systemd-python ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./handler.py);

  # answers the given request, or, from a terminal, every pending one; one
  # that pops up on its own drops the input of its first DELAY seconds, which
  # was meant for whatever had the focus
  mkReview =
    delay:
    pkgs.writeShellApplication {
      name = "hostrun-review";
      text = ''
        shopt -s nullglob
        [ "$#" -gt 0 ] || set -- "$XDG_RUNTIME_DIR"/hostrun/*
        [ "$#" -gt 0 ] || echo 'nothing pending'
        for dir; do
          # control characters are shown instead of interpreted, so that the
          # command can't hide parts of itself
          cat -v "$dir/request"
          echo
          # unlike sleep, takes in what's typed meanwhile
          read -rs -t ${toString delay} -N 4096 || true
          read -rp 'run it? [y/N] ' answer
          if [ "$answer" != y ]; then
            answer=deny
          elif [ -e "$dir/root" ]; then
            # the rest of the line, verbatim, is sudo's password
            IFS= read -rsp 'sudo password: ' password
            echo
            answer="allow $password"
          else
            answer=allow
          fi
          # read-write, so that a fifo left without its prompt can't block this
          { echo "$answer" 1<>"$dir/answer"; } 2>/dev/null || echo 'already withdrawn'
        done
      '';
    };
  review = mkReview 0;

  # takes the description, the request and whether it's for root (non-empty
  # if so), prints the answer line (deny, allow, or allow and sudo's
  # password); SIGTERM withdraws the request
  prompt = pkgs.writeShellApplication {
    name = "hostrun-prompt";
    runtimeInputs =
      (with pkgs; [
        config.programs.zellij.package
        coreutils
        gnused
        jq
      ])
      # standalone Home Manager has no notify
      ++ lib.optional (osConfig != null) config.lib.agents.notify;
    text = ''
      desc=$1 request=$2 root=$3
      # where hostrun-review finds it, and the sandboxes can't
      mkdir -p "$XDG_RUNTIME_DIR/hostrun"
      dir=$(mktemp -d -p "$XDG_RUNTIME_DIR/hostrun")
      reviewPane=""
      cleanup() {
        set +e
        [ -z "$reviewPane" ] || timeout 5 zellij -s "$session" action close-pane -p "$reviewPane"
        rm -rf "$dir"
      } >/dev/null 2>&1
      trap cleanup EXIT
      trap exit HUP PIPE TERM # so that the EXIT trap runs
      printf '%s' "$request" >"$dir/request"
      [ -z "$root" ] || touch "$dir/root" # for hostrun-review
      # the first line written here is the answer; read-write, so that opening
      # it doesn't wait for a writer
      mkfifo "$dir/answer"
      exec 3<>"$dir/answer"
      # just the description: it's only an alert, the answer takes a review
      notify -t "hostrun: $(head -1 "$dir/request")" <<<"$desc" &
      # the review, in a floating pane in the tab of the zellij pane that the
      # agent was started in, if any; a hung session would block zellij
      sandboxEnv() { tr '\0' '\n' <"/proc/$RELAY_PID/environ" | sed -n "s/^$1=//p"; }
      float() {
        session=$(sandboxEnv ZELLIJ_SESSION_NAME)
        [ -n "$session" ] || return
        tab=$(timeout 5 zellij -s "$session" action list-panes -t -j |
          jq --arg pane "$(sandboxEnv ZELLIJ_PANE_ID)" \
            '.[] | select(.is_plugin | not) | select(.id == ($pane | tonumber)) | .tab_id')
        reviewPane=$(timeout 5 zellij -s "$session" run --floating --tab-id "$tab" \
          --close-on-exit --name hostrun -- ${lib.getExe (mkReview 1)} "$dir")
      }
      float || true
      IFS= read -r answer <&3
      echo "$answer"
    '';
  };

  # the user's session variables for the approved command's bash, minus the
  # ones the sandbox drops too
  bashEnv = pkgs.writeText "hostrun-env" ''
    . ${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh
    unset BASH_ENV GIT_EXTERNAL_DIFF
  '';
in
{
  home.packages = [ review ];

  agents.skills.hostrun = {
    description = "run a command outside the sandbox, as the user or as root, on this or another host, after the user approves it; use when a command can't work in the sandbox, e.g. it needs the user's SSH keys or user services, or writes outside the bound paths";
    commands = [ client ];
    text = ''
      `hostrun -d DESC [-r] -c CMD` asks the user to approve running CMD, a
      single argument, with `bash -c`; `hostrun -d DESC -f FILE` runs FILE's
      content the same way. FILE is read inside the sandbox, so it can be in
      your scratchpad, or `/dev/stdin` with a heredoc. DESC is a short
      one-line description of what the command does, e.g. `list the files in
      X's wine prefix`: the user's notification shows only DESC, and the
      review shows it next to the command.

      hostrun blocks until the user answers, which can take minutes, then
      runs the command as the user on this host, in the current directory,
      or, with `-h HOST`, over ssh as the user on HOST, in the user's home
      there (unlike your own `ssh HOST`, which logs in as `agent`); with
      `-r`, as root, through sudo, which the user authenticates in the
      review, so don't use `sudo` in CMD itself. stdout, stderr and the exit
      status are passed through, stdin is `/dev/null`, and exit status 77
      means the user denied it. Paths that only exist in the sandbox, such as
      anything under `/tmp`, don't exist outside it.

      The user reviews every `hostrun` command (with `-f`, the file's
      content) before approving it, and sees nothing else, so you MUST NOT
      make it run files you wrote (e.g. `hostrun -c 'bash x.sh'`), and you
      SHOULD write it for readability: e.g. use `-h HOST` instead of `ssh
      HOST` in the command, and organize long commands as `-f` scripts with
      comments and descriptive names instead of huge one-liners or layers
      of quoting.
    '';
  };

  agents.relays.hostrun = lib.concatStringsSep " " [
    (lib.getExe handler)
    (lib.getExe prompt)
    "http://${host}:${toString decisionPort}/v1/systemone"
    "${./questions.json}"
  ];
  systemd.user.services."hostrun@".Service.Environment = "BASH_ENV=${bashEnv}";
}
