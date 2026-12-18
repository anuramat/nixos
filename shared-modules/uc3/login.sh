#!/usr/bin/env bash
# makes sure that the shared ssh master for uc3 is up, logging in if it isn't;
# run by the relay's handler, and by ssh itself before it connects to `uc3`

set -euo pipefail

# the hub's alone (hub.py): its callers retry unattended, the user doesn't
breaker=${UC3_BREAKER-}

# the ssh master lives in uc3-master.service: it outlives its callers, and
# systemd serializes its starts, so parallel cold starts share one login.
# a refused login trips the breaker: a caller's retry loop must not be able to
# lock the TOTP token, so a human has to clear it
ssh -O check _uc3 2>/dev/null && exit
if [ -e "$breaker" ]; then
	echo "uc3: ERROR: logins disabled since $(<"$breaker") after a refused login; rm $breaker to re-enable" >&2
	exit 255
fi
systemctl --user start uc3-master && exit
cat "$STATE_DIRECTORY/login.err" >&2
if ! grep -q 'Permission denied' "$STATE_DIRECTORY/login.err"; then
	echo "uc3: ERROR: cluster unreachable" >&2
elif [ "$breaker" != "" ]; then
	date -Is >"$breaker"
	echo "uc3: ERROR: login failed; logins disabled until $breaker is removed" >&2
fi
exit 255
