# aerc against a local JMAP server

Kagi Mail runs Stalwart, and `pkgs.stalwart` runs in the sandbox, so the aerc JMAP patches and
`mail-pick` (`home-modules/heavy-linux/mail/`) are tested against a local one.

- aerc forces `https` for `jmap://`: give Stalwart a TLS listener (`tls.implicit = true`,
  `[certificate.default]` with a self-signed cert for `localhost`; `nix run nixpkgs#openssl --`),
  and run aerc and Python with `SSL_CERT_FILE=cert.pem`.
- Minimal config: rocksdb for every `[storage]` role, `directory = "internal"`,
  `[authentication.fallback-admin]`; then `POST /api/principal` as the admin for a `domain` and
  an `individual` (`roles: ["user"]`).
- Seed with `Email/set` `create` (`bodyValues` + `textBody`), 400 per call: blob uploads hit a
  1000 files/hour quota, and the default rate limit gives 429s (raise
  `http.rate-limit.account`).
- Stalwart's defaults match what the patches assume (`maxObjectsInGet` 500,
  `maxCallsInRequest` 16); it rejects `"filter": null` in `Email/query` (omit the key), and
  matches subjects by stemmed whole words in any case.
- Drive aerc in `tmux -L NAME new-session -d -x 160 -y 45`; assert on the selection with
  `:echo {{.Subject}}`. Type `:clear<Enter>`, not Escape, before a command (Escape + `:` reads
  as Alt). Quit with `:quit -f` and wait before restarting, or the leveldb cache is still
  locked and aerc silently uses an in-memory one -- which is also how to exercise that backend.
- The user's `FZF_DEFAULT_OPTS` applies inside aerc too.
- What aerc asks the server: `log-file` and `log-level = debug` in `[general]`, then grep
  `> POST `.
- To edit a patch: copy `...programs.aerc.package.src`, apply the patches with `patch -p1`, and
  `go test ./worker/jmap/` (`-race` works).
