# the global justfile: `just -g RECIPE`, from any directory

# print the repos with something to commit or push: ghq's, ~/notes and /etc/nixos
[group('git')]
[no-exit-message]
check:
    #!/usr/bin/env bash
    # prints the repo at $2, if it's dirty, without the first $1 characters of its path
    dirty() {
        cd "$2" || return
        local status
        status=$(starship module git_status)
        printf %s "$status" | ansifilter | grep -q '\S' || return
        echo "${2:$1}$(tput setaf 1)$status$(tput sgr0)"
    }
    export -f dirty
    root=$(ghq root)
    found=$(
        for repo in ~/notes /etc/nixos; do [ -d "$repo" ] && echo "$repo"; done |
            xargs -P 0 -I {} bash -c 'dirty 0 {}' | LC_ALL=C sort
        ghq list -p | xargs -P 0 -I {} bash -c "dirty $((${#root} + 1)) {}" | LC_ALL=C sort
    )
    [ -z "$found" ] && { echo "all clean!" >&2; exit; }
    echo "$found" >&2
    exit 1

# delete ghq repos
[group('git')]
grm query="":
    #!/usr/bin/env bash
    repos=$(ghq list | fzf -1 -q {{ quote(query) }}) || exit 0
    echo $'\t'"${repos//$'\n'/$'\n\t'}"
    read -rsn1 -p $'delete? (y/*):\n' choice
    [ "$choice" = y ] || exit 0
    xargs -I{} bash -c 'yes | ghq rm {} 2>/dev/null' <<<"$repos"

# list the hooks in ghq repos
[group('git')]
ghooks:
    @find "$(ghq root)" -wholename '*/.git/hooks/*' -not -name '*.sample'

# add every ghq repo to zoxide
[group('git')]
zoxide-add-ghq:
    find "$(ghq root)" -maxdepth 3 -mindepth 3 -print0 | xargs -0 zoxide add

# allow vaultwarden signups, until `signups-off` or a reboot of the server
[group('server')]
signups-on:
    ssh -t r 'echo SIGNUPS_ALLOWED=true | sudo tee /run/vaultwarden-signups.env && printf "[Service]\nEnvironmentFile=/run/vaultwarden-signups.env\n" | sudo systemctl edit --runtime --stdin vaultwarden && sudo systemctl restart vaultwarden'

# forbid them again
[group('server')]
signups-off:
    ssh -t r 'sudo systemctl revert vaultwarden && sudo systemctl restart vaultwarden'

# publish photos on ctrl.sn
[group('server')]
[no-cd]
[positional-arguments]
photos +files:
    rsync -rP --chmod=D755,F644 "$@" r:/var/www/photo/fullsize/
    ssh r make -C /var/www

# format a drive as LUKS with btrfs, leaving it open as /dev/mapper/NAME
[group('disks')]
luks-usb device name:
    sudo cryptsetup luksFormat --type luks2 {{ device }}
    sudo cryptsetup luksOpen {{ device }} {{ name }}
    sudo mkfs.btrfs -v /dev/mapper/{{ name }}
