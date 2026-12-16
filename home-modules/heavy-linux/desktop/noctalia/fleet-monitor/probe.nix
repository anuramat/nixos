# list the units running under the agent user's systemd (`systemd-run --user`
# jobs, scopes, custom slices; agent hosts only) on the given host, as
# `job<TAB>UNIT<TAB>ELAPSED<TAB>ETA<TAB>DESC<TAB>OWNER` (ETA, DESC and OWNER
# are set by `job run`, see overlays/agent-job.nix; empty for other units and jobs
# without them),
# the current user's sandboxed agent sessions and live zellij sessions, as
# the lines of agents/sessions, plus the
# bgm5powerctl profile (bgm5 only) as `power<TAB>MODE`, the battery charge
# (laptops only) as `battery<TAB>PERCENT` and the runtime PM state of nvidia
# GPUs as `gpu<TAB>STATUS`, or `gpu<TAB>vm` for a GPU passed through to a VM,
# and the processes that use an awake one as `gpuproc<TAB>NAME`;
# units are read from the world-readable cgroupfs, so it needs neither the
# agent's user bus nor its ssh key; the current host is queried directly
# instead of over ssh
{
  pkgs,
  lib,
  inputs,
  sessionsProbe,
}:
let
  hosts = lib.attrNames inputs.self.hosts;
  remote = pkgs.writeText "fleet-probe-remote" ''
    # jobs exist only on agent hosts, the only ones with an agent user
    if u=$(id -u ${inputs.self.consts.agent.username} 2>/dev/null); then
      # every cgroup with processes, minus the manager itself and its dbus
      find /sys/fs/cgroup/user.slice/user-$u.slice/user@$u.service -name cgroup.procs \
        -not -path '*/init.scope/*' -not -path '*/session.slice/*' | while read -r f; do
        d=''${f%/cgroup.procs}
        pid=$(head -1 "$f" 2>/dev/null) && [ -n "$pid" ] || continue
        read -r t < <(ps -o etime= -p "$pid") || continue
        unit=''${d##*/} eta="" desc="" owner=""
        if [[ $unit =~ ^job-(.*)\.service$ ]]; then
          j=${inputs.self.consts.agent.sharedDir}/jobs/''${BASH_REMATCH[1]}
          eta=$(head -1 "$j/eta" 2>/dev/null) desc=$(head -1 "$j/desc" 2>/dev/null)
          owner=$(head -1 "$j/owner" 2>/dev/null)
        fi
        printf 'job\t%s\t%s\t%s\t%s\t%s\n' "$unit" "$t" "$eta" "$desc" "$owner"
      done
    fi
    # fan/tctl profile, see bgm5's power.nix
    ! command -v bgm5powerctl >/dev/null || printf 'power\t%s\n' "$(bgm5powerctl status)"
    # the system battery; peripherals' batteries are named after their device
    for b in /sys/class/power_supply/BAT*/capacity; do
      [ ! -e "$b" ] || printf 'battery\t%s\n' "$(<"$b")"
    done
    # reading this, unlike nvidia-smi, doesn't wake a suspended GPU; having the
    # GPU open doesn't keep it awake (the driver suspends it once it's idle),
    # and only nvidia-smi tells which processes use it, but an awake GPU
    # suspends only ~20s after the last query, so polling it would keep the GPU
    # awake: it's queried only while the GPU is awake, and once it lists
    # nothing, not for the next 30s, unless the GPU has suspended since
    # (runtime_suspended_time grows only while it's suspended), so that
    # whatever woke it shows up at once
    for g in /sys/bus/pci/drivers/nvidia/*:*; do
      [ -e "$g" ] || continue
      s=$(<"$g/power/runtime_status")
      printf 'gpu\t%s\n' "$s"
      [ "$s" = active ] || continue
      idle=$XDG_RUNTIME_DIR/fleet-gpu-idle-''${g##*/} slept=$(<"$g/power/runtime_suspended_time")
      [[ $(cat "$idle" 2>/dev/null) != "$slept" || $(($(date +%s) - $(stat -c %Y "$idle"))) -ge 30 ]] || continue
      nvidia-smi pmon -c 1 -i "''${g##*/}" | awk '$2 ~ /^[0-9]+$/ { print $2 }' |
        xargs -r ps -o comm= -p | sort -u | xargs -rd '\n' printf 'gpuproc\t%s\n' | grep . ||
        echo "$slept" >"$idle"
    done
    # libvirt binds vfio-pci to a passed-through device while the VM runs; 0x03
    # is the display class, unlike the GPU's HDMI audio function
    for c in /sys/bus/pci/drivers/vfio-pci/*/class; do
      [[ ! -e $c || $(<"$c") != 0x03* ]] || printf 'gpu\tvm\n'
    done
    ${sessionsProbe}
  '';
in
pkgs.writeShellApplication {
  name = "fleet-probe";
  runtimeInputs = with pkgs; [
    bash
    coreutils
    findutils
    gawk
    gnugrep
    openssh
    procps
  ];
  text = ''
    [ "$1" != "$HOSTNAME" ] || exec bash <${remote}
    exec ssh "_bg-$1" bash -s <${remote}
  '';
  passthru = { inherit hosts; };
}
