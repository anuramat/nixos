export NIX_CONFIG := "extra-experimental-features = nix-command flakes pipe-operators"
host := `hostname`
keys_dir := `pwd` / "nixos-configurations" / host / "keys"
rebuild := "nixos-rebuild --sudo switch"
nonlocal_substituters := `nix config show substituters | tr ' ' '\n' | grep -v '^http:' | xargs`
# prints the host that $1 is the name or the alias of
resolve := 'nix eval --raw .#hosts --apply "hs: with builtins; head (filter (n: elem \"$1\" [ n (getAttr n hs).alias ]) (attrNames hs))"'

default: switch

[private]
nixos-pre:
    # store keys in repo:
    mkdir -p "{{ keys_dir }}"
    # set locale to get deterministic ordering
    ssh-keyscan -q "$(hostname)" | LC_ALL=C sort > "{{ keys_dir }}/known_hosts"
    # find public keys and copy
    grep -rL PRIVATE "$HOME/.ssh" | grep '\.pub$' | xargs cp -ft "{{ keys_dir }}"
    # copy binary cache public key
    cp -ft "{{ keys_dir }}" "/etc/nix/cache.pem.pub" 2>/dev/null || true
    # syncthing device id, once syncthing has generated its cert
    syncthing device-id > "{{ keys_dir }}/syncthing-id" 2>/dev/null || rm -f "{{ keys_dir }}/syncthing-id"

# run a nix command with the flags for NETWORK: "online"; "nonlocal", without
# the other hosts, i.e. remote builders and `http:` substituters; "offline"
[private]
net network cmd:
    {{ cmd }} {{ if network == "online" { "" } else if network == "nonlocal" { "--builders '' --option substituters " + quote(nonlocal_substituters) } else if network == "offline" { "--offline --builders ''" } else { error("network: online | nonlocal | offline") } }}

# switch this host
[group('build')]
switch network="online": nixos-pre (net network rebuild)

# switch TARGET, a host or its alias, from this host; TARGET fetches what its substituters have itself, the rest is copied from this host
[group('build')]
push target network="online": (build target network) (net network rebuild + " --ask-sudo-password --use-substitutes --flake .#" + shell(resolve, target) + " --target-host " + target)

# build the system of TARGET, a host or its alias, without activating it; .gcroots/HOST keeps the latest from being garbage collected
[group('build')]
build target=host network="online": (net network "nix build -o .gcroots/" + shell(resolve, target) + " .#nixosConfigurations." + shell(resolve, target) + ".config.system.build.toplevel")

# print the settings that APPS, or every app, have changed at runtime, and that this config doesn't declare
[group('util')]
drift *apps:
    nix run ".#nixosConfigurations.{{ host }}.config.home-manager.users.$USER.drift.command" -- {{ apps }}

[group('util')]
update-agents:
    [ $(git status --porcelain | wc -l) = 0 ]
    nix flake update claude-code claude-desktop codex chatgpt
    git add flake.lock
    git commit -m 'agents: bump claude-code, claude-desktop, codex, chatgpt'

# print the README badges that count a keyword in the code
[group('util')]
readme-labels:
    #!/bin/sh

    style=flat-square
    user=anuramat
    repo=nixos

    mkParams() {
      keyword=$1
      logo=$2
      color=$3
      labelColor=$4
      logoColor=$5
      printf %s "![$keyword](https://img.shields.io/github/search?query=repo%3A$user%2F$repo%20$keyword"
      printf '&%s' "style=$style" "logo=$logo" "color=$color" "labelColor=$labelColor" "label=$keyword" "link=$link"
      # "logoColor=$logoColor"
      printf '&link=%s' "https%3A%2F%2Fgithub.com%2Fsearch%3Fq%3Drepo%253A$user%252F$repo%2520$keyword%26type%3Dcode"
      printf %s ")"
      echo
    }

    mkParams TODO nixos blue black blue
    mkParams BUG gnubash purple black purple
    mkParams FUCK cplusplus red black red
