# a host's data in the fleet's state, {jobs, hardware, zellij, sessions},
# as home-modules/linux/fleet and agents/sessions publish it -> its section's
# cells and rows: power profile, battery, an awake dGPU (`dgpu(vm)` while
# passed through to a VM) and zellij sessions in the header; jobs, each with
# the session that ran it, if one did, as HOST:PROJECT:ID, then a `dgpu` row
# with the processes that use the awake dGPU as its children, then a row per
# directory that sandboxed sessions were started in: its name, the project, in
# the title color while one of them is working or blocked, with a row per
# session as its children: its id (`-` without one); if it reports its status
# to its zellij pane (OSC 7501), the time since the report and the state (what
# it waits for, if it says; with the progress, if reported), which, if it
# shares the directory, a `*` follows while it holds that directory's lock; if
# it reports context usage, the tokens in the context window out of its size; its
# title, if it reports one; and the report's message;
# the tasks it reports (subagents, background commands) are its children, each
# with the time since the report, its state and description

include "sessions";

# of a report
def since: {since: (.updated_ms / 1000 | floor)};
# with $mark after the state
def state($mark): {
  text: ((if .state == "Blocked" then .kind // .state else .state end | ascii_downcase) + $mark
    + (.progress | if . then " \(.)%" else "" end)),
  style: ({Blocked: "error", Error: "error", Working: "on_surface"}[.state] // "outline")
};

def host:
  (.hardware // {}) as $hw
  | (.zellij // []) as $z
  | ($z | map(select(.clients == 0)) | length) as $detached
  | {
    cells: [
      ($hw.power | select(. == "quiet") | {text: "quiet", style: "error"}),
      ($hw.gpu // [] | .[] | select(. == "active") | {text: "dgpu", style: "error"}),
      (select($hw.vm) | {text: "dgpu(vm)", style: "error"}),
      ($hw.battery // [] | .[] | {text: "\(.)%", style: "outline"}),
      # `z` for a lone detached session, else `z(detached/total)`
      (select($z != []) | {
        text: (if $z | length == 1 and $detached == 1 then "z" else "z(\($detached)/\($z | length))" end),
        style: "on_surface_variant"
      })
    ],
    children: (
      [.jobs // [] | .[] | {cells: [
        # a `job run` job goes by its name
        {text: (.unit | sub("^job-"; "") | sub("\\.service$"; ""))},
        {since: .started},
        # empty without an ETA, to keep the description in its column
        (.eta | if . then {until: .} else {text: ""} end),
        # the session that ran it; likewise
        {text: (.owner // ""), style: "outline"},
        (.desc | select(.) | {text: ., style: "on_surface_variant", width: 50})
      ]}]
      + ([$hw.gpuprocs // [] | .[] | {cells: [{text: ., style: "on_surface_variant"}]}]
        | if . != [] then [{cells: [{text: "dgpu"}], children: .}] end)
      + (.sessions // [] | reports($z) | group_by(.cwd) | map({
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
            (.context | select(.) | {
              text: "\(.total_input_tokens / 1000 | round)/\(.context_window_size / 1000 | round) kT",
              style: "outline"
            }),
            (.title | select(.) | {text: .}),
            (.status.msg | select(.) | {text: ., style: "on_surface_variant"})
          ], children: (.tasks | map({cells: [since, state(""), {text: (.title // .id), style: "on_surface_variant"}]}))}
        ))
      }))
    )
  };
