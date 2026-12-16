#!/usr/bin/env bash
# {power, battery, gpu, gpuprocs, vm}: the bgm5powerctl profile (bgm5 only,
# see its power.nix), the system batteries' charge (laptops only; peripherals'
# are named after their device), the runtime PM state of each nvidia GPU, the
# processes that use an awake one, and whether a GPU is passed through to a VM
power=null
! command -v bgm5powerctl >/dev/null || power=$(bgm5powerctl status | jq -R .)
batteries=() gpus=() procs=() vm=false
for b in /sys/class/power_supply/BAT*/capacity; do
	[ ! -e "$b" ] || batteries+=("$(<"$b")")
done
# reading this, unlike nvidia-smi, doesn't wake a suspended GPU; having the
# GPU open doesn't keep it awake (the driver suspends it once it's idle), and
# only nvidia-smi tells which processes use it, but an awake GPU suspends only
# ~20s after the last query, so polling it would keep the GPU awake: it's
# queried only while the GPU is awake, and once it lists nothing, not for the
# next 30s, unless the GPU has suspended since (runtime_suspended_time grows
# only while it's suspended), so that whatever woke it shows up at once
for g in /sys/bus/pci/drivers/nvidia/*:*; do
	[ -e "$g" ] || continue
	s=$(<"$g/power/runtime_status")
	gpus+=("$s")
	[ "$s" = active ] || continue
	idle=$XDG_RUNTIME_DIR/fleet-gpu-idle-${g##*/} slept=$(<"$g/power/runtime_suspended_time")
	[[ $(cat "$idle" 2>/dev/null) != "$slept" || $(($(date +%s) - $(stat -c %Y "$idle"))) -ge 30 ]] || continue
	mapfile -t found < <(nvidia-smi pmon -c 1 -i "${g##*/}" | awk '$2 ~ /^[0-9]+$/ { print $2 }' \
		| xargs -r ps -o comm= -p | sort -u)
	procs+=("${found[@]}")
	((${#found[@]})) || echo "$slept" >"$idle"
done
# libvirt binds vfio-pci to a passed-through device while the VM runs; 0x03
# is the display class, unlike the GPU's HDMI audio function
for c in /sys/bus/pci/drivers/vfio-pci/*/class; do
	[[ ! -e $c || $(<"$c") != 0x03* ]] || vm=true
done
# the arrays as JSON
list() { jq -nc '$ARGS.positional' --args "$@"; }
jq -nc --argjson power "$power" --argjson battery "$(list "${batteries[@]}")" --argjson gpu "$(list "${gpus[@]}")" \
	--argjson gpuprocs "$(list "${procs[@]}")" --argjson vm "$vm" \
	'{$power, battery: $battery | map(tonumber), $gpu, $gpuprocs, $vm}'
