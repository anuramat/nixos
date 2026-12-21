#!/usr/bin/env bash
# gh draft CMD DIR: the issue or PR that an agent drafted in DIR (see
# default.nix); a PR's patches are applied in the repo's clone in ghq,
# which is cloned at, or fetched up to, just the commit they apply to:
# - review: rebuilds branch DIR's name from the patches, and opens its diff
# - base: checks out the commit that the patches apply to
# - checkout: rebuilds the branch, and checks it out
# - send: files the issue, or rebuilds the branch and opens the PR from it,
#   gh asking where to push it, e.g. to a new fork
usage() {
	echo 'usage: gh draft {review|base|checkout|send} DIR' >&2
	exit 2
}
[ "$#" -eq 2 ] || usage
cmd=$1 dir=$(realpath "$2")
case $cmd in review | base | checkout | send) ;; *) usage ;; esac
repo=$(<"$dir/repo") title=$(<"$dir/title") name=${dir##*/}

shopt -s nullglob
patches=("$dir"/*.patch)
if [ "${#patches[@]}" -eq 0 ]; then
	[ "$cmd" = send ] || {
		echo "no patches in $dir" >&2
		exit 1
	}
	exec gh issue create -R "$repo" -t "$title" -F "$dir/body.md"
fi

base=$(sed -n '/^base-commit: /{s///p;q}' "${patches[@]}")
: "${base:?no base-commit line in the patches}"
url=https://github.com/$repo clone=$GHQ_ROOT/github.com/$repo
if [ ! -e "$clone" ]; then
	git clone --depth=1 --revision="$base" "$url" "$clone"
elif ! git -C "$clone" cat-file -e "$base^{commit}" 2>/dev/null; then
	# a full clone stays full: --depth would cut BASE's history off
	depth=()
	[ "$(git -C "$clone" rev-parse --is-shallow-repository)" = false ] || depth=(--depth=1)
	git -C "$clone" fetch "${depth[@]}" "$url" "$base"
fi

cd "$clone" || exit
[ "$cmd" != base ] || exec git checkout --detach "$base"
git checkout -B "$name" "$base"
git am "${patches[@]}"
[ "$cmd" != review ] || exec nvim -c "DiffviewOpen $base..$name"
[ "$cmd" != send ] || exec gh pr create -R "$repo" -t "$title" -F "$dir/body.md"
