# long-running jobs, run as the agent user under `systemd-run --user`, so they
# outlive sandboxed sessions and show up in the fleet monitor; every command runs on
# the job's host over ssh, even when it's this one; the job's dir
# /home/agent/shared/jobs/NAME on HOST holds `log` and `result`, plus `desc`,
# `eta` (seconds since the epoch) and `owner` (the session that ran it, see
# sessions/, as HOST:PROJECT:ID; none for a job run outside of one), shown by
# the fleet monitor, and `work`,
# the working dir, staged by the caller (e.g. `rsync ... HOST:DIR/work`) or
# created by `job run`; CMD gets a dir of its own, so that its files (e.g. a
# `nix build` out-link named `result`) can't clobber job's
{
  config,
  pkgs,
  inputs,
  ...
}:
let
  inherit (inputs.self.consts.agent) username sharedDir;
  # the ExecStopPost; a script, since systemd saves a transient unit with every
  # `$` doubled, so an inline `$$` comes back as `$$$$` after a reload (e.g. a
  # rebuild), and the job's result as the shell's PID; takes the job's dir
  writeResult = pkgs.writeShellScript "job-result" ''
    echo "$SERVICE_RESULT $EXIT_CODE $EXIT_STATUS" >"$1/result.tmp" && mv "$1/result.tmp" "$1/result"
  '';
  job = pkgs.writeShellApplication {
    name = "job";
    runtimeInputs = with pkgs; [
      coreutils
      openssh
    ];
    text = ''
      usage="usage: job run HOST:NAME -d DESC [-e WHEN] -- CMD... | job eta HOST:NAME WHEN | job wait [-f] HOST:NAME | job stop HOST:NAME"
      die() {
        echo "job: $*" >&2
        exit 1
      }

      (($#)) || die "$usage"
      sub=$1
      shift
      opts=()
      if [[ $sub == wait && ''${1-} == -f ]]; then
        opts=(-f)
        shift
      fi

      # everything runs as the agent user on the job's host; get there first,
      # passing just NAME, and the caller's session, if it's in one: its
      # project is the directory that its sandbox, pid 1 here, was started in
      if [[ $(id -un) != ${username} ]]; then
        [[ ''${1-} == *:* ]] || die "$usage"
        session=$(${config.lib.agents.sessions.id})
        [ -z "$session" ] || session=$(uname -n):$(basename "$(readlink /proc/1/cwd)"):$session
        # shellcheck disable=SC2029 # expanded locally on purpose, then %q-quoted
        ssh "''${1%%:*}" "$(printf '%q ' env "JOB_SESSION=$session" job "$sub" "''${opts[@]}" "''${1#*:}" "''${@:2}")" || {
          rc=$?
          ((rc != 255)) || rc=4 # ssh itself failed
          exit "$rc"
        }
        exit
      fi

      (($#)) || die "$usage"
      name=$1
      shift
      [[ $name =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "bad name: $name"
      D=${sharedDir}/jobs/$name
      unit=job-$name

      case $sub in
      run)
        desc="" eta=""
        # stops after `--`
        while getopts d:e: opt; do
          case $opt in
          d) desc=$OPTARG ;;
          e) eta=$(date -d "$OPTARG" +%s) ;;
          *) die "$usage" ;;
          esac
        done
        shift $((OPTIND - 1))
        [ -n "$desc" ] || die "-d DESC is required: a short description of the job for the fleet monitor, e.g. -d 'smoke test of A on B'"
        (($#)) || die "$usage"
        mkdir -p "$D/work"
        [ ! -e "$D/result" ] || die "$D/result exists, the job already ran"
        printf '%s\n' "$desc" >"$D/desc"
        [ -z "$eta" ] || echo "$eta" >"$D/eta"
        [ -z "''${JOB_SESSION-}" ] || printf '%s\n' "$JOB_SESSION" >"$D/owner"
        # without --expand-environment=no, systemd would expand $VARs in CMD;
        # append, since ExecStopPost reopens the log;
        # Type=exec: return once CMD runs, not right after the fork, so that
        # `job wait` finds the log, which tells it the job exists
        exec systemd-run --user --unit="$unit" --collect --expand-environment=no \
          --working-directory="$D/work" -p Type=exec -p StandardOutput="append:$D/log" \
          -p ExecStopPost="${writeResult} $D" \
          "$@"
        ;;
      eta)
        (($# == 1)) || die "$usage"
        eta=$(date -d "$1" +%s)
        echo "$eta" >"$D/eta"
        ;;
      stop)
        exec systemctl --user stop "$unit"
        ;;
      wait)
        if [ ! -e "$D/log" ]; then
          echo "job $name: no such job"
          exit 2
        fi
        cgroup=/sys/fs/cgroup/user.slice/user-$UID.slice/user@$UID.service/app.slice/$unit.service
        # the result is written before the cgroup goes away, so a job that
        # vanished without one is lost (e.g. reboot)
        poll() {
          until [ -e "$D/result" ]; do
            [ -d "$cgroup" ] || [ -e "$D/result" ] || return 3
            sleep 5
          done
        }
        rc=0
        if ((''${#opts[@]})); then
          poll &
          pid=$!
          # new lines only; exits after poll does, once the rest is printed
          tail -n 0 -F --pid="$pid" "$D/log" 2>/dev/null || true
          wait "$pid" || rc=$?
        else
          poll || rc=$?
        fi
        if ((rc)); then
          echo "job $name: lost"
          exit 3
        fi
        read -r result <"$D/result"
        echo "job $name: $result"
        # a cancelled job is "success killed TERM"
        [[ $result == "success exited 0" ]]
        ;;
      *)
        die "$usage"
        ;;
      esac
    '';
  };
in
{
  # installed for the agent user only (nixos-modules/base/agent.nix), for the
  # call over ssh; the jobs skill runs it by its store path
  lib.agents.job = job;
}
