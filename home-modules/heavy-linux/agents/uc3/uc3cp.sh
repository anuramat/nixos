#!/usr/bin/env bash
# uc3cp uc3:PATH DIR | uc3cp PATH uc3:[DIR]
# Copy a file or a directory from or to uc3 via croc (bypasses the VPN: ~40
# MB/s vs ~1 MB/s through ssh), then verify every file's md5 against the other
# end's. The path on the cluster is absolute or relative to the home there;
# the source has no trailing slash, and lands inside DIR under its own
# basename.
set -euo pipefail
[[ $# == 2 && ($1 == uc3:* || $2 == uc3:*) && ! ($1 == uc3:* && $2 == uc3:*) ]] || {
	echo "usage: uc3cp uc3:PATH DIR | uc3cp PATH uc3:[DIR]" >&2
	exit 2
}
src=$1 dst=$2
name=$(basename "${src#uc3:}")
# the cluster's end is this script's own croc, uploaded when the cluster
# doesn't have this very build yet, in place of the last one: a croc of
# another version at the other end never finds this one on the relay
here=$(readlink -f "$(command -v croc)")
croc=.cache/uc3cp/$(basename "${here%/bin/croc}")
# shellcheck disable=SC2029
ssh -n uc3 "test -x $croc" \
	|| ssh uc3 "rm -rf .cache/uc3cp && mkdir -p .cache/uc3cp && cat >$croc.tmp && chmod +x $croc.tmp && mv $croc.tmp $croc" <"$here"
# croc names the relay room after the code's first 4 characters, so those have
# to be random, or concurrent copies end up in the same room
code=$(head -c 10 /dev/urandom | base32 | tr '[:upper:]' '[:lower:]')
# the cluster's md5 sums, and the output of a sender here
theirs=$(mktemp) log=$(mktemp) && trap 'rm -f "$theirs" "$log"; kill $(jobs -p) 2>/dev/null || :' EXIT
# --overwrite: what's there already is replaced, where croc would otherwise
# keep it, or wait for an answer
# the code goes to the cluster over stdin, since the login node shows every
# user's command lines; --no-local: the two ends are never on one network, and
# concurrent senders on one login node would share the first one's local relay
if [[ $src == uc3:* ]]; then
	src=${src#uc3:} mine=$dst
	# the sender's output, which repeats the code, is dropped; prints the
	# sender's PID, then the md5 sums
	# shellcheck disable=SC2029 # $src, $name and $pid expand here on purpose
	ssh uc3 "read -r CROC_SECRET || exit; export CROC_SECRET; nohup ~/$croc --yes send --no-local $src </dev/null >/dev/null 2>&1 & echo \$!
  cd \$(dirname $src) && find $name -type f -exec md5sum {} + | sort -k2" <<<"$code" >"$theirs"
	read -r pid <"$theirs" && sed -i 1d "$theirs"
	mkdir -p "$dst"
	CROC_SECRET=$code croc --yes --overwrite --out "$dst" || {
		# shellcheck disable=SC2029
		ssh -n uc3 "kill $pid"
		exit 1
	}
else
	dst=${dst#uc3:} mine=$(dirname "$src")
	CROC_SECRET=$code croc --yes send --no-local "$src" </dev/null >/dev/null 2>"$log" &
	# it says so once it has taken stock of the files
	until grep -q 'On the other computer' "$log"; do
		kill -0 $! 2>/dev/null || exit 1
		sleep 0.2
	done
	# shellcheck disable=SC2029 # $dst and $name expand here on purpose
	ssh uc3 "read -r CROC_SECRET || exit; export CROC_SECRET; mkdir -p ${dst:-.} && cd ${dst:-.} && ~/$croc --yes --overwrite >&2 && find $name -type f -exec md5sum {} + | sort -k2" <<<"$code" >"$theirs"
	wait
fi
(cd "$mine" && find "$name" -type f -exec md5sum {} + | sort -k2) | diff - "$theirs" \
	&& echo "verified $(wc -l <"$theirs") file(s)"
