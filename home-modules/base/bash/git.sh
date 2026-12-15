#!/usr/bin/env bash

# XXX checked ok
g() {
	# cd to ghq repo
	# $1? - query (zoxide style)
	local -r root="$(ghq root)"
	local -r repo_relative_paths="$(find "$root" -mindepth 3 -maxdepth 3 | sed "s#$root/\?##")"
	local path
	local args=()
	[ "$1" != "" ] && args=(-f "$1")
	path=$(fzf "${args[@]}" <<<"$repo_relative_paths") || return
	cd "$root/$(head -n 1 <<<"$path")" || return
}
