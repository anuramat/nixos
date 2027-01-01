# AGENTS.md

This is the user's NixOS and Home Manager flake at `/etc/nixos`. It configures
NixOS hosts, Home Manager profiles, a nixvim setup, local overlays, ragenix
secrets, desktop services, AI-agent wrappers, and some server/web services.

## Agent Workflow

- Keep changes narrow and rooted in the actual checkout. If the user names one
  host, module, file, wrapper, or command, avoid adjacent cleanup unless it is
  required for the requested change.
- Prefer focused Nix evals or parse checks while debugging. Do not rebuild the
  whole system unless the user asks for that level of verification.
- `nix flake check` only evaluates: after bumping `nixpkgs`,
  `nixpkgs-unstable` or the input of a patched package, run `nix build
  --dry-run` on each host's toplevel, and build the patched and out-of-tree
  derivations from its "will be built" list (not the whole system). The
  overlays patch sources with `substituteInPlace --replace-fail` and patch
  files written against specific versions, and the out-of-tree Rust packages
  vendor C libraries that nixpkgs' cargo hook may start linking from nixpkgs
  (`dontCargoUseSystemLibs`, or add the library to `buildInputs`).
- The sandbox has no user bus (`systemctl --user` fails, cgroups are
  read-only). To test a Home Manager module's user units and scripts, write a
  throwaway `pkgs.testers.runNixOSTest` in `/tmp` and `nix build --no-link -L
  -f` it (KVM works): import the module function with `pkgs // { APP = stub;
  }`, map its `Service` to `serviceConfig`, `Install.WantedBy` to
  `wantedBy` and `home.packages` to `environment.systemPackages`; a user with
  `linger = true`, commands as `sudo -u alice
  XDG_RUNTIME_DIR=/run/user/1000 systemctl --user ...`. Take nixpkgs from
  `(builtins.getFlake "git+file://...").inputs.nixpkgs.outPath` with
  `--impure`. The test linter rejects a helper named `log`.
- Use `nixos-option OPTION` for NixOS option exploration.

Useful repo commands:

- `nix develop`: enter the dev shell with `just`, `nh` and `nixfmt`, and install
  the pre-commit hook (`parts/pre-commit.nix`): treefmt, statix, deadnix, Nix
  parsing, shellcheck, and yamllint.
- `nix fmt`: format through treefmt.
- `nix build .#checks.x86_64-linux.pre-commit`: run the hooks on every file,
  without fixing anything; the dev shell doesn't put `prek`, which runs them,
  on `PATH`.
- `nix develop .#typst-eq`: dev shell with `cargo`, `clippy` and `cargo-insta`
  for the crate in `overlays/typst-eq/daemon`; `nix develop .#fleet` likewise
  for `overlays/fleet`; `nix develop .#pebble` for the watchapp in
  `nixos-configurations/anuramat-root/pebble/app`, see the README there.
- `nix flake check`: the `checks` output evaluates every host's toplevel
  (firing all assertions) without building it.
- `just switch [NETWORK]`: `nixos-rebuild switch` on the current host;
  `just build [HOST] [NETWORK]` builds HOST's system without activating it,
  and roots it at `.gcroots/HOST`, so the latest build of each host survives
  GC; `just push HOST [NETWORK]` builds HOST's system the same way, then
  switches HOST to it. HOST is a name or an alias from the `hosts` registry;
  NETWORK is `online` (default), `nonlocal` (no remote builders or `http:`
  substituters) or `offline`.
- `nix build .#nixosConfigurations.HOST.pkgs.PKG`: a package from HOST's
  `pkgs` (overlays applied).
- `just drift [APP...]`: print the settings that apps changed at runtime and
  the config doesn't declare, e.g. to save them to it. Each module registers
  its own script as `drift.scripts.APP` (`home-modules/base/drift.nix`); the
  recipe runs them from the checkout, so no switch is needed in between.
- `just update-agents`: bump the AI agent flake inputs.

The repo uses the experimental Nix pipe operator (`|>`); raw parse/eval
commands may need the `pipe-operators` experimental feature.

## Deploying

The user deploys the changes, not you. Once you're done with one, your final
message MUST say how to deploy it, or that there's nothing to deploy (e.g. only
docs changed):

- Hosts: which ones need a switch (`just switch`, `just push HOST`), and in
  which order, if it matters, e.g. when both ends of a protocol change.
- Restarts: what keeps running the old version after the switch, and has to be
  restarted by hand, typically zellij, the agents' sessions, or the whole host.
- Breakage: what the switch, or a restart above, interrupts or breaks. What
  matters most is the agents' long-running sessions and jobs: if they're
  affected, say it first, and how to avoid it, e.g. what to wait for. If you
  can change the code so that they survive the switch, do that instead.
- Migration: the steps to take by hand before or after the switch, as commands,
  e.g. for state in an old format or place.

Leave out the points with nothing to say, except breakage: say that running
sessions are safe only if you've checked it. What to check:

- A host's toplevel differs with every commit, as its registry holds the flake
  itself: `nix run nixpkgs#nix-diff -- OLD.drv NEW.drv` shows what else does.
  `ssh HOST nixos-version --configuration-revision` prints the commit that HOST
  runs; a switch also brings everything that landed since.
- A running session keeps its agent, wrapper and sandbox (binds, environment)
  until it's restarted, but the commands on its `PATH` and the files in
  `~/.config` change under it at once: a new command that needs a new bind or
  relay fails there.
- Home Manager restarts the active user units that changed. For a relay's
  service, that kills the calls in progress, e.g. a `hostrun` command or a
  waiting `agent-lock`; for its socket, it cuts the relay off from every running
  sandbox, as they bind the old socket file.
- The zellij server runs the old version until it's restarted, which kills
  every session in it; the agents' have to be resumed then. Until then, the new
  client, which `agent-lock`, `agent-sessions` and `agent-spawn` use, has to
  work with the old server: it doesn't even find it if
  `CLIENT_SERVER_CONTRACT_VERSION` (`zellij-utils/src/consts.rs`) changed.
- The agents' jobs (`job run`) are units of the `agent` user, which outlive a
  switch, but not a reboot, e.g. for a new kernel.
- The fleet's hub, on anuramat-root, and each host's daemon are updated by
  their own host's switch, so in between, the old one talks to the new one.

## Flake Shape

`flake.nix` holds literal inputs and imports `./outputs.nix` (a flake-parts
composition root). `outputs.nix` turns direct directory children into public
flake outputs, so adding, removing, or renaming a direct child is an API
change: `nixos-configurations/`, `home-configurations/` (each entry also needs
a `homeSystems` entry in `outputs.nix`), `nixos-modules/`, `home-modules/`,
`nixvim-modules/`, `shared-modules/` (usable from both NixOS and standalone
Home Manager), `overlays/`, `templates/` (flake templates; some are also
shipped in agent skill directories).

The editor is nixvim-based, not a hand-written `init.lua`. `nixvim-modules`
mirrors the Home Manager layers: `base` (minimal editor) and `heavy`, which is
only meaningful on top of `base`.

`outputs.nix` also exposes:

- `hosts`: a hand-written registry of `{ system, builder, local, alias }`
  plus a required `description` per host. Cross-host facts come from this
  registry, never from evaluating sibling configurations, so adding a host or
  changing its flags means updating it. `builder` enables
  `nixos-modules/base/builder.nix`; `local` (physical machines)
  imports `nixos-modules/local/` from `outputs.nix`, not from the host.
  `hosts.nix` asserts the registry against the configurations. Host changes
  can affect secrets, SSH, substituters, and remote builds on every other host.
- `consts`: constants shared by NixOS, Home Manager and nixvim modules, read
  directly as `inputs.self.consts` (grep for consumers). Multiple users are a
  non-goal. Per-host Home Manager overrides must be keyed
  `home-manager.users.${inputs.self.consts.user.username}`, never a literal
  username.
- `keys`: per-host key material discovered from `nixos-configurations/*/keys/`;
  the single source of truth for key discovery.

## Layering

- `nixos-modules/base/`: every NixOS host. `nixos-modules/local/`: hosts
  flagged `local`. `nixos-modules/laptop/`: imported by laptop hosts.
  `nixos-modules/flashback.nix`: imported by the hosts with a GPU.
- `home-modules/` layers: `base` (CLI, cross-platform), `linux` (Linux-only
  CLI), `local` (physical machines, cross-platform), `local-linux`, `heavy`
  (editor, toolchains, cross-platform GUI apps), `heavy-linux` (Niri desktop,
  AI agents, Linux-only GUI apps). `local`, `local-linux`, `heavy` and
  `heavy-linux` are always imported together on NixOS, so Linux-only additions
  belong in the `-linux` layers: keeping `local` and `heavy` Darwin-clean is
  what makes `anuramat-darwin` evaluate. Opt-in feature modules (`pss`, `todo`)
  are imported by the layer that enables them.
- navi cheats follow the layers: the ones that work on every host are files in
  `home-modules/base/navi/cheats/`; a module outside `base` registers the
  cheats of its own commands as `navi.cheats.TAG` (a NixOS module does it under
  `home-manager.users`), so a host lists only what it has.
- The agents' sandbox hides `~/.config` but for an allowlist, as apps keep logins
  there: when you configure a new tool that is useful for agents, add its entry to
  `configPaths` in `home-modules/heavy-linux/agents/sandbox.nix`, unless it holds
  credentials.
- Per-host details live in `nixos-configurations/*/default.nix`.
- The ctrl.sn website (Rust) lives in
  `nixos-configurations/anuramat-root/web/ctrlsn/`, with its own `AGENTS.md`;
  it is not a flake: `index.nix` imports its `default.nix` with the flake's
  inputs, and its `nix-build`/`nix-shell` take them from `NIX_PATH`.

## Secrets and Keys

- `shared-modules/age.nix` creates an `age.secrets` entry for every
  `secrets/*.age` file; `secrets/secrets.nix` computes recipients from the
  `keys` output.
- The private `nixos-pre` recipe, run before every `just switch`,
  refreshes the current host's public keys under `keys/`.

## Surprising Or Complex Parts

- A host is a distributed-build client iff some other host has `builder =
  "default"` (`nix.distributedBuilds` in `nixos-modules/base/nix.nix`), so a
  default builder never forwards builds, while an `"on-demand"` one does.
- `nixos-modules/base/agent.nix`, on every host, accepts ssh from sandboxed
  agents on other hosts as `consts.agent.username`. The bwrap
  sandbox binds `secrets/agent.age` read-only and replaces `/etc/ssh` with its
  own `ssh_config`. It has to be the top-level system file: inside the sandbox
  root is unmapped, so store-owned files show as nobody's, and ssh rejects a
  user config or an `Include` owned like that but not the system file itself.
  sshd runs every session of that user through a logging `ForceCommand`
  (`journalctl -t agent-ssh`) with forwarding disabled. The public half lives
  in `consts.agent.publicKey`, not under `keys/`, because every `*.pub` there
  is authorized for the primary user and `builder`.
- anuramat-root is the hub of everything unattended on uc3
  (`nixos-configurations/anuramat-root/uc3`, with a README): a user of its
  own (`consts.uc3.hub`) holds the only session that logs in by itself, and
  sshd runs every ssh session of that user through a forced command that
  passes the client's command on to the cluster and logs it
  (`journalctl -t uc3-hub`). In a sandbox, `uc3` is that hub, reached with the
  agents' key; outside, `ssh uc3` is the user's own, straight to the cluster,
  with a master and a login per host (`home-modules/heavy-linux/agents/uc3`).
  Both share `shared-modules/uc3`. The hub keeps a snapshot of the queue,
  with the session that submitted each job, which the caller names and the
  hub keeps off the cluster.
- The hosts share state, events and messages through the fleet core
  (`overlays/fleet`, a Rust crate, SLOP): a hub on anuramat-root
  (`nixos-configurations/anuramat-root/fleet`), and a daemon per host
  (`home-modules/linux/fleet`) with a replica of the state, which the `fleet`
  CLI reads and writes locally. Modules publish their data with
  `fleet.publishers.NAME` and handle messages with `fleet.handlers.TYPE`. The
  fleet monitor renders the replica, as does its watchapp for the Pebble, over
  http from anuramat-root (`nixos-configurations/anuramat-root/pebble`), whose
  rows are laid out there, so that changing them doesn't take a new build of the
  app; notify-forward and mail-notify go by its
  active host (the one the user is at, from the hosts' presence); `agent-send
  HOST:PROJECT:ID` reaches sessions on other hosts through it.
- `overlays/default.nix` is applied globally by the base NixOS module, so
  overlay edits can affect system packages, Home Manager, and nixvim.
- Home Manager activation helpers in `home-modules/base/lib.nix` mutate JSON
  and YAML files in place, so some configs are not simple `xdg.configFile`
  declarations; their `drift` counterparts print what such a file holds beyond
  the merged value.
- Agent commands, instruction files, configs and bubblewrap wrappers are
  generated from Nix in `home-modules/heavy-linux/agents`. The instructions'
  sections (`agents.instructions.SECTION`) and the skills
  (`agents.skills.NAME`) are options, set by the module of whatever they
  document; `instructions.nix` and `skills/` hold the rest. Commands that reach
  out of the sandbox (`hostrun`, `agent-sessions`, `agent-send`,
  `agent-lock`) are relays: `agents.relays.NAME = HANDLER` (`agents/relay/`)
  creates a socket-activated `$XDG_RUNTIME_DIR/NAME.sock`, binds it into every
  sandbox, and logs each call to `journalctl --user -u 'NAME@*'`.
- Agents work in git worktrees of their own (`agent-worktree`), and take the
  lock that the sessions started in the same directory share on it
  (`agents/sessions/`) only to land a branch (`agent-land`), or to work in the
  repo directly. `agent-lock` waits for
  it; it is released at the end of the holder's turn, and taken away only from
  a holder that reports being idle to its zellij pane; hence the sandbox
  wrappers refuse to start in a terminal outside zellij.
- The sandbox wrappers start only in the root of a git repo (not of a linked
  worktree, whose git directory is elsewhere) or in a scratch directory, and
  bind just that read-write.
- Agents keep their memories in the repo that they work in, in `memory/`
  (`agents/memory.nix`), not in their own stores, which are off. The index,
  `memory/MEMORY.md`, reaches every session: the claude wrapper adds it to the
  system prompt, as claude cuts a hook's output at 10000 characters, and codex
  gets it from a `SessionStart` hook.
- The agents' files outside the repos are all in `consts.agent.homeDir`
  (`/home/agent`): `jobs` and `data`, which the sandboxes write to only over
  ssh, as `agent`, and `scratch`, which they write to directly, as the user.
- A session started under `consts.agent.scratchDir`
  (`/home/agent/scratch/TOPIC`, e.g. by `agent-spawn --scratch=TOPIC`)
  is blind: the sandbox wrapper masks `agents.sandbox.hiddenPaths`, which the
  modules add the paths to that hold existing ideas (repos, notes, memories,
  transcripts). Codex's transcripts stay readable, as `codex queue` and the
  fleet monitor read them from outside.
- Claude and Codex title a session once, so their `UserPromptSubmit` and
  `Stop` hooks (`agents/frontends/{claude,codex}.nix`) have haiku title it
  again (`agents/frontends/title.nix`), in the background, whenever it has
  got new requests: the user's prompts and the `<agent-message>`s from other
  sessions, not the other notifications; a `/rename` stops it (in Claude until
  `/rename auto`, `/clear` or `/branch`). Claude takes a title only from a
  hook's output, so its own is a prompt behind; its status line picks the
  session's title, writes it to a file next to the transcript for every other
  reader, and reports it to the zellij pane (OSC 7501), whose frame shows it
  (a patch in `overlays/`); Codex's hook reports it itself.
- The Codex wrappers intentionally pass dangerous approval/sandbox flags to the
  wrapped tool, while the wrapper itself uses bubblewrap. Distinguish Codex's
  own sandbox from this outer wrapper.
- Niri starts from a bash profile autostart script and a user systemd service,
  not from a display manager.
- Noctalia GUI changes land in `$XDG_STATE_HOME/noctalia/settings.toml`; to
  save them to the config, follow the procedure at the top of
  `home-modules/heavy-linux/desktop/noctalia/default.nix`.
- keyd `lettermod` remaps (`nixos-modules/laptop/keyboard.nix`) apply only to
  the keyboard IDs each laptop host lists in `services.keyd.keyboards.main.ids`.
- Theming (`shared-modules/stylix.nix`, `nixos-modules/local/rice.nix`) is
  cross-cutting: a theme change can affect boot visuals, desktop apps,
  terminals, and nixvim.
