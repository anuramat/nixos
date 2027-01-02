# for the probe's lines (see default.nix), read with -R, each split by tabs

# a directory's name, the project of the sessions started in it
def project: sub("/+$"; "") | sub(".*/"; "");

# the sandboxed sessions: `pid` (of its bwrap, a relay's RELAY_PID), `full_id`
# (the sha256 of the agent's own session id, null without one), `name` (the
# wrapper), `cwd`, `project`, `pane` (its zellij SESSION:PANE), `origin` (the
# directory of the project that it was spawned for, which isn't its `cwd` if
# that's a scratch directory; null if it wasn't spawned), `lock` (`lock`
# if it holds the lock of its directory, and empty otherwise), `blocker`
# (what it needs from the user, null if nothing, see ../notify), `context`
# (context window usage), `title` (the Codex session's title, if
# available) and `activity` (what Codex says it's doing in the current turn,
# see ../frontends/codex.nix)
def sessions:
  map(((.[9] | fromjson?) // {}) as $metadata | {
    pid: .[0],
    full_id: (.[1] | if . == "" then null end),
    name: .[2],
    cwd: .[3],
    project: (.[3] | project),
    pane: "\(.[4]):\(.[5])",
    origin: (.[6] | if . == "" then null end),
    lock: .[7],
    blocker: (.[8] | fromjson? // null),
    title: $metadata.title,
    activity: $metadata.activity,
    context: ($metadata.context_window | if . then {total_input_tokens, context_window_size} end)
  });

# the sessions in `.`, running, and the ones in $records, {full_id, name,
# session, cwd} (see default.nix), each once, the running one if there's one,
# with `project`
def known($records):
  [.[], ($records[] | .project = (.cwd | project))]
  | map(select(.full_id)) | group_by(.full_id) | map(first(.[] | select(.pid)) // .[0]);

# the shortest prefix of the full id in `.`, at least 4 long, that no other
# one of $ids starts with
def short($ids):
  . as $id
  | first(range(4; length) | $id[:.] | select(. as $p | $ids | map(select(startswith($p))) | length == 1))
    // $id;

# the running sessions, each with `id`, the shortest prefix of its full id
# that tells it apart from the other sessions of its project, running or
# recorded (see known), as git abbreviates commit hashes
def ids($records):
  known($records) as $known
  | map(.project as $p
    | .id = (.full_id | if . then short([$known[] | select(.project == $p).full_id]) end));

# the sessions in `.` whose full id starts with $id, at least 4 hex digits
def matching($id):
  map(select($id | test("^[0-9a-f]{4,}$")) | select(.full_id | startswith($id)));

# the sessions, each with `status` and `tasks`, the reports of the program in
# its pane on itself and on its tasks (subagents, background commands), and
# `title`, which Claude reports with the id `title` (see ../frontends/claude.nix);
# a status without a message takes the session's `activity` as one.
# $zellij is what home-modules/linux/fleet publishes.
def reports($zellij):
  ($zellij | map({key: .name, value: .panes}) | from_entries) as $panes
  | map((.pane | capture("^(?<s>.*):(?<p>[^:]*)$")) as $at
    | ($panes[$at.s][$at.p] // []) as $r
    | .activity as $activity
    | . + {
      # the report on the program as a whole has no id, unlike the ones on its tasks
      status: ($r | map(select(.id | not)) | first | if . and $activity then .msg //= $activity end),
      tasks: ($r | map(select(.id and .id != "title"))),
      title: (($r | map(select(.id == "title")) | first | .title) // .title)
    });
