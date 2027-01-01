#!/usr/bin/env bash
# The emulator of a Pebble Time 2, headless, on a given version of the
# firmware, in which null dereferences crash an app like on a watch.
#
# emulator.sh build TAG       get and build the firmware, e.g. v4.48.4
# emulator.sh run             boot it, without the apps of the previous run
# emulator.sh pbl ARGS...     pbl emulator, e.g. screenshot, touch, swipe; its paths are
#                             absolute, or in the firmware's directory
# emulator.sh pebble ARGS...  the pebble tool, e.g. install, logs, emu-button
set -euo pipefail

here=$(dirname "$(realpath "$0")")
src=/tmp/pebbleos
lib=$(nix build --no-link --print-out-paths 'nixpkgs#stdenv.cc.cc.lib')/lib

# pbl ARGS...: the firmware's own tool, whose host tools link libatomic
pbl() {
	cd "$src"
	LIBRARY_PATH=$lib nix develop -c pbl "$@"
}

command=$1
shift
case $command in
	build)
		git clone --depth 1 --branch "$1" --recurse-submodules --shallow-submodules --jobs 8 \
			https://github.com/coredevices/PebbleOS "$src"
		git -C "$src" apply "$here/null-reads.patch"
		pbl configure --board qemu_emery
		pbl build
		;;
	run) SDL_AUDIODRIVER=dummy pbl run --decoration none -- -display none </dev/null ;;
	pbl) pbl emulator "$@" ;;
	pebble)
		# 5.5 is the first that can talk to this firmware, and newer than pebble.nix's;
		# it keeps track of the phone simulator, which uses libstdc++, in TMPDIR
		TMPDIR=$src/build LD_LIBRARY_PATH=$lib PYTHONWARNINGS=ignore \
			uvx -q --python 3.13 --from pebble-tool==5.5.1 \
			pebble "$@" --qemu localhost:12344 --qemu-console localhost:12345 --pypkjs --platform emery
		;;
	*) exit 2 ;;
esac
