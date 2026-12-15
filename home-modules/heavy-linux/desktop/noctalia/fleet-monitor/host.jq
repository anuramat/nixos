# fleet-probe's lines (read with -R) -> a host section: power profile, battery,
# an awake dGPU (`dgpu(vm)` while passed through to a VM) and zellij sessions
# in the header; jobs, each with the session that ran it, if one did, as
# HOST:PROJECT:ID, then a `dgpu` row with the processes that use the
# awake dGPU as its children, then a row per directory that sandboxed sessions
# were started in: its name, the project, in the title color while one of them
# is working or blocked, with a row per session as its children: its id (`-`
# without one); if it reports its status to its zellij pane (OSC 7501), the
# time since the report and the state (what it waits for, if it says; with the
# progress, if reported), which, if it shares the directory, a `*` follows
# while it holds that directory's lock; if it has a status line, the tokens in
# the context window out of its size, and its title; and the report's message;
# the tasks it reports (subagents, background commands) are its children, each
# with the time since the report, its state and description

include "etime";
include "sessions";

# of a report
def since: {since: (.updated_ms / 1000 | floor)};
# with $mark after the state
def state($mark): {
  text: ((if .state == "Blocked" then .kind // .state else .state end | ascii_downcase) + $mark
    + (.progress | if . then " \(.)%" else "" end)),
  style: ({Blocked: "error", Error: "error", Working: "on_surface"}[.state] // "outline")
};

[inputs | split("\t")]
| (now | floor) as $now
| [kind("zellij")] as $z
| ($z | map(select(.[1] == "0")) | length) as $detached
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
        # the session that ran it; likewise
        {text: .[4], style: "outline"},
        (.[3] | select(. != "") | {text: ., style: "on_surface_variant", width: 50})
      ]}]
      + ([kind("gpuproc") | {cells: [{text: .[0], style: "on_surface_variant"}]}]
        | if . != [] then [{cells: [{text: "dgpu"}], children: .}] end)
      + (sessions | group_by(.cwd) | map({
        key: .[0].cwd,
        cells: [{
          text: .[0].project,
          style: (if any(.status.state | IN("Working", "Blocked")) then "primary" else "outline" end)
        }],
        children: ((length > 1) as $shared | map(
          (if $shared and .lock != "" then "*" else "" end) as $lock
          | {key: .pane, cells: [
            {text: (.id // "-"), style: "outline"},
            # empty without a report, to keep the status line's cells in their columns
            (.status | if . then since, state($lock) else {text: ""}, {text: $lock} end),
            (.line | select(.)
              | {
                  text: (.context_window | "\(.total_input_tokens / 1000 | round)/\(.context_window_size / 1000 | round) kT"),
                  style: "outline"
                },
                (.session_name | select(.) | {text: .})),
            (.status.msg | select(.) | {text: ., style: "on_surface_variant"})
          ], children: (.tasks | map({cells: [since, state(""), {text: (.title // .id), style: "on_surface_variant"}]}))}
        ))
      }))
    )
  }
