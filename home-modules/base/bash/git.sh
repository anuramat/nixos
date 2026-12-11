#!/usr/bin/env bash

# TODO reconsider stderr/stdout depending on usecases
# TODO more local/readonly
# TODO total rehaul, then move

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

__gitgud_picker() {
	# pick a subset of a list
	# stdin - NL separated list
	# stdout - NL separated list
	local repos
	repos="$(fzf -1)" || return 1
	echo "$repos"
	echo $'\t'"${repos//$'\n'/$'\n\t'}" >&2
}

# XXX checked ok
__cd_gh_owner() {
	local -r path="$(ghq root)/github.com/$1"
	mkdir -p "$path" || return 1
	cd "$path" || return 1
}

# XXX checked ok
gclone() {
	# $1? - a single repo name
	local repos=$1

	# no repo name? open picker
	[ "$repos" = "" ] && {
		repos=$(gh repo list | cut -f 1 | __gitgud_picker) || {
			echo "Selection cancelled"
			return
		}
	}

	local -a list
	mapfile -t list <<<"$repos"
	for repo in "${list[@]}"; do
		local owner
		owner=$(gh repo view "$repo" --json owner --jq '.owner.login') || return 1
		__cd_gh_owner "$owner" || return 1
		gh repo clone "$repo"
	done
	cd "$(basename "${repo%/}")" || return 1 # return to stfu the linter
}

# XXX checked ok
gfork() {
	local -r repo="$1"
	local auth_output
	auth_output=$(gh auth status --active) || return 1
	local user
	user=$(grep -oP 'account \K\S+' <<<"$auth_output")
	__cd_gh_owner "$user" || return 1
	gh repo fork "$repo" --default-branch-only --clone
	cd "$(basename "${repo%/}")" || return 1 # return to stfu the linter
}

# XXX checked ok
gcreate() {
	# creates and clones a repo with minimum amount of gh features turned on
	# $1 - name
	# $2? - public|private
	local -r name="$1" visibility="${2:-private}"
	local path
	case "$visibility" in
		private | public) ;;
		*) return 1 ;;
	esac

	path=$(ghq create "$name") || return 1
	cd "$path" || return 1
	git commit --allow-empty -m "init"
	gh repo create "--$visibility" --disable-issues --disable-wiki --push --source "$path"
	gh repo set-default
	gh repo edit --enable-projects=false
}
