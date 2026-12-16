# claude and codex TUIs, for hook and settings changes

Never run `claude` or `codex` from PATH in the sandbox, not even `--version`: they are the
bwrap wrappers. Run the unwrapped binaries, nested in tmux (`tmux -L rig`, `capture-pane -p`).

- Hooks from `agents/sessions`: build them from the worktree with `nix build --impure --expr`
  over `config.home-manager.users.USER.lib.agents.sessions.withHooks` and
  `lib.agents.busyHook`, wrapped in `pkgs.writeText` so the scripts build. Hooks defined in
  `frontends/claude.nix`: build `hm.home.activation.claudeSettings.data` in `pkgs.writeText`,
  and grep the script's store path out of the settings JSON it references.
- Claude: `$CLAUDE_CODE_EXECPATH --setting-sources project,local --settings FILE --model haiku`,
  under `env -i` with a scratch `AGENT_SESSION_DIR` and a stub `agent-sessions` first in PATH.
  Leaving out the user's settings keeps their notify hook from pinging them; put `tui` and
  `skipDangerousModePermissionPrompt` in FILE. Delete `~/.config/claude/projects/-tmp-...`
  afterwards.
- A new cwd shows a trust dialog whose default is "No, exit" (send Down, then Enter), then
  possibly a Chrome extension dialog (Escape).
- Settings that change what a session loads (`skillOverrides`, `syncClaudeAiSkills`) need no
  TUI: `-p PROMPT --output-format stream-json --verbose --no-session-persistence </dev/null`
  prints an `init` message with `skills` and `slash_commands`; put the keys under test in
  `.claude/settings.local.json` of a scratch cwd. To include the user's settings without
  firing their hooks: `--setting-sources user,project,local --settings
  '{"disableAllHooks":true}'`. TUI-only commands: type the prefix and capture the completions.
- A status line command that saves its input shows `session_name`, which falls back to claude's
  own title; the UserPromptSubmit input has `session_title` only for a title that was set
  (`/rename` or a hook).
- Codex: the unwrapped store binary with a scratch `CODEX_HOME` (a copy of `auth.json`, a
  hand-written `config.toml`); pick "Trust all" at the hooks prompt.
- tmux targets need the colon (`-t c:`): a bare `-t c` can match a window in another session.
- Drop inbox files mid-tool-call or mid-reply to hit PostToolUse or Stop.
