# for the probe's lines (see default.nix), read with -R, each split by tabs

# the sandboxed sessions: `pid` (of its bwrap, a relay's RELAY_PID), `id`
# (null without one), `name` (the wrapper), `cwd`, `project` (its name),
# `pane` (its zellij SESSION:PANE), `lock` (`lock` if it holds the lock of its
# directory, and empty otherwise), `context` (context window usage) and
# `title` (the saved Codex thread name, if available)
def sessions:
  map(((.[7] | fromjson?) // {}) as $metadata | {
    pid: .[0],
    id: (.[1] | if . == "" then null end),
    name: .[2],
    cwd: .[3],
    project: (.[3] | sub("/+$"; "") | sub(".*/"; "")),
    pane: "\(.[4]):\(.[5])",
    lock: .[6],
    title: $metadata.title,
    context: ($metadata.context_window | if . then {total_input_tokens, context_window_size} end)
  });

# the sessions, each with `status` and `tasks`, the reports of the program in
# its pane on itself and on its tasks (subagents, background commands), and
# `title`, which Claude reports with the id `title` (see ../frontends/claude.nix).
# $zellij is what home-modules/linux/fleet publishes.
def reports($zellij):
  ($zellij | map({key: .name, value: .panes}) | from_entries) as $panes
  | map((.pane | capture("^(?<s>.*):(?<p>[^:]*)$")) as $at
    | ($panes[$at.s][$at.p] // []) as $r
    | . + {
      # the report on the program as a whole has no id, unlike the ones on its tasks
      status: ($r | map(select(.id | not)) | first),
      tasks: ($r | map(select(.id and .id != "title"))),
      title: (($r | map(select(.id == "title")) | first | .title) // .title)
    });
