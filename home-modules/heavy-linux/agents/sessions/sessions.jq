# for the probe's lines (see default.nix), read with -R, each split by tabs

# the fields of the lines of the kind $k
def kind($k): .[] | select(.[0] == $k) | .[1:];

# the sandboxed sessions: `pid`, `name` (the wrapper), `cwd`, `pane` (its
# zellij SESSION:PANE), `status` and `tasks`, the reports of the program in
# that pane on itself and on its tasks (subagents, background commands), and
# `line`, the last input of claude's status line
def sessions:
  # zellij session -> terminal pane id -> the reports of the program in it
  ([kind("panes") | {
      key: .[0],
      value: (.[1] | fromjson? // [] | map(select(.is_plugin | not) | {key: (.id | tostring), value: .program_status})
        | from_entries)
    }] | from_entries) as $reports
  | [kind("session") | ($reports[.[3]][.[4]] // []) as $r | {
      pid: .[0],
      name: .[1],
      cwd: .[2],
      pane: "\(.[3]):\(.[4])",
      # the report on the program as a whole has no id, unlike the ones on its tasks
      status: ($r | map(select(.id | not)) | first),
      tasks: ($r | map(select(.id))),
      line: (.[5] | fromjson? // null)
    }];
