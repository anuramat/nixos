# for the probe's lines (see default.nix), read with -R, each split by tabs

# the fields of the lines of the kind $k
def kind($k): .[] | select(.[0] == $k) | .[1:];

# the sandboxed sessions: `pid` (of its bwrap, a relay's RELAY_PID), `id`
# (PROJECT-HASH, null without the hash), `name` (the wrapper), `cwd`,
# `project` (its name), `pane` (its zellij SESSION:PANE), `lock` (`lock` if it
# holds the lock of its directory, `busy` if it was told that the directory is
# busy, and empty otherwise), `status` and `tasks`, the reports of the program
# in that pane on itself and on its tasks (subagents, background commands),
# and `line`, the last input of claude's status line
def sessions:
  # zellij session -> terminal pane id -> the reports of the program in it
  ([kind("panes") | {
      key: .[0],
      value: (.[1] | fromjson? // [] | map(select(.is_plugin | not) | {key: (.id | tostring), value: .program_status})
        | from_entries)
    }] | from_entries) as $reports
  | [kind("session") | ($reports[.[4]][.[5]] // []) as $r | (.[3] | sub("/+$"; "") | sub(".*/"; "")) as $project | {
      pid: .[0],
      id: (if .[1] == "" then null else "\($project | gsub("[^A-Za-z0-9._-]"; "-"))-\(.[1])" end),
      name: .[2],
      cwd: .[3],
      project: $project,
      pane: "\(.[4]):\(.[5])",
      lock: .[6],
      # the report on the program as a whole has no id, unlike the ones on its tasks
      status: ($r | map(select(.id | not)) | first),
      tasks: ($r | map(select(.id))),
      line: (.[7] | fromjson? // null)
    }];
