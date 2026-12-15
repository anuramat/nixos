#!/usr/bin/env bash
# runs the command on uc3, for the uc3 relay (home-modules/heavy-linux/agents)
# and for the hub (nixos-configurations/anuramat-root/uc3)
# no policy on what runs -- only auth and host-pinning

set -euo pipefail

uc3-login
# BatchMode: never answer a prompt here; every login goes through uc3-master,
# and ProxyCommand keeps ssh from connecting on its own once the master is gone.
# ssh's own diagnostics already reach the caller's stderr
# ssh joins the arguments with spaces, as with a plain `ssh uc3 CMD...`
# ssh hands its stdio to the master, which can keep it after ssh is gone:
# stderr until the remote command ends, all of it until a dead connection is
# noticed. A caller that hung up may be waiting for EOF on its stdout and
# stderr, so ssh gets pipes for those
{ ssh -o BatchMode=yes -o ProxyCommand=false -- _uc3 "$@" 2>&1 >&3 3>&- | cat >&2 3>&-; } 3>&1 | cat
