# fleet-probe's lines (read with -R) -> a host section: power profile, battery,
# an awake dGPU (`dgpu(vm)` while passed through to a VM) and zellij sessions
# in the header; jobs, then a `dgpu` row with the processes that use the
# awake dGPU as its children, then sandboxed sessions as rows: one for each
# that reports its status to its zellij pane (OSC 7501) or has a status line,
# with the time since the report, the state (what it waits for, if it says;
# with the progress, if reported), the model with its effort, the tokens in
# the context window out of its size, and the report's message, its project in
# the title color while it's working or blocked, then the rest, grouped by
# project dir basename

include "etime";

[inputs | split("\t")] as $lines
| (now | floor) as $now
| def kind($k): $lines[] | select(.[0] == $k) | .[1:];
[kind("zellij")] as $z
| ($z | map(select(.[1] == "0")) | length) as $detached
# zellij session -> terminal pane id -> the record of the program as a whole,
# as opposed to the ones of its tasks, which have an id
| ([kind("panes") | {
    key: .[0],
    value: (.[1] | fromjson? // [] | map(select(.is_plugin | not)
      | {key: (.id | tostring), value: (.program_status[]? | select(.id == null))}) | from_entries)
  }] | from_entries) as $status
| [kind("session") | {
    name: .[0],
    project: (.[1] | sub("/+$"; "") | sub(".*/"; "")),
    status: $status[.[2]][.[3]],
    line: (.[4] | fromjson? // null)
  }] as $sessions
| {
    offline: false,
    cells: [
      (kind("power") | select(.[0] == "quiet") | {text: "quiet", style: "error"}),
      (kind("gpu") | .[0] | select(. == "active" or . == "vm")
        | {text: (if . == "vm" then "dgpu(vm)" else "dgpu" end), style: "error"}),
      (kind("battery") | {text: "\(.[0])%", style: "outline"}),
      # `z` for a lone detached session, else `z(detached/total)`
      (select($z != []) | {
        text: (if $z | length == 1 and $detached == 1 then "z" else "z(\($detached)/\($z | length))" end),
        style: "on_surface_variant"
      })
    ],
    children: (
      [kind("job") | {cells: [
        # a `job run` job goes by its name
        {text: (.[0] | sub("^job-"; "") | sub("\\.service$"; ""))},
        {since: ($now - (.[1] | etime))},
        # empty without an ETA, to keep the description in its column
        (.[2] | if . == "" then {text: ""} else {until: tonumber} end),
        (.[3] | select(. != "") | {text: ., style: "on_surface_variant", width: 50})
      ]}]
      + ([kind("gpuproc") | {cells: [{text: .[0], style: "on_surface_variant"}]}]
        | if . != [] then [{cells: [{text: "dgpu"}], children: .}] end)
      + ($sessions | map(select(.status or .line) | {cells: [
        {
          lead: {
            text: .project,
            style: (if .status.state | IN("Working", "Blocked") then "primary" else "outline" end)
          },
          text: "(\(.name))",
          style: "outline"
        },
        # empty without a report, to keep the status line's cells in their columns
        (.status | if . then
          {since: (.updated_ms / 1000 | floor)},
          {
            text: ((if .state == "Blocked" then .kind // .state else .state end | ascii_downcase)
              + (.progress | if . then " \(.)%" else "" end)),
            style: ({Blocked: "error", Error: "error", Working: "on_surface"}[.state] // "outline")
          }
        else {text: ""}, {text: ""} end),
        (.line | select(.)
          | {text: "\(.model.id | ltrimstr("claude-"))\(.effort.level | if . then "/\(.)" else "" end)", style: "outline"},
            {
              text: (.context_window | "\(.total_input_tokens / 1000 | round)/\(.context_window_size / 1000 | round) kT"),
              style: "outline"
            }),
        (.status.msg | select(.) | {text: ., style: "on_surface_variant"})
      ]}))
      + ($sessions | map(select(.status or .line | not))
        | group_by(.project)
        | map({cells: [{
            text: "\(.[0].project)(\(if length > 1 then length else .[0].name end))",
            style: "outline"
          }]}))
    )
  }
