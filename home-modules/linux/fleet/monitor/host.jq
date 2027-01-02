# a host's data in the fleet's state, {jobs, hardware, zellij, sessions},
# as home-modules/linux/fleet and agents/sessions publish it -> its section's
# cells and rows: power profile, battery and an awake dGPU (`dgpu(vm)` while
# passed through to a VM) in the header; jobs, each with
# the session that ran it, if one did, as HOST:PROJECT:ID, then a `dgpu` row
# with the processes that use the awake dGPU as its children, then a row per
# directory that sandboxed sessions were started in, or spawned for: its name,
# the project, in
# the title color while one of them is working or blocked, with a row per
# session as its children: its id (`-` without one), as TOPIC:ID if it was
# started in a scratch directory instead; if it reports its status
# to its zellij pane (OSC 7501), the state (what it waits for, if it says; how
# long it has been on the task while working; with the progress, if
# reported), which, if it shares the directory, a `*` follows while it holds
# that directory's lock; if it reports context usage, the tokens in the
# context window out of its size; its title, if it reports one; and the
# report's message (for codex, its activity, see agents/sessions);
# if it's stuck until the user acts, `blocker` is the cell that says why, for the
# watchapp: what it needs from the user, unless it has gone on since, or, in the
# error color, how its turn failed; not for a spawned one, as it's the business
# of the session that spawned it;
# the tasks it reports (subagents, background commands) are its children, each
# with its state, likewise, and description

include "sessions";

# a report's state, with how long it has been working (or blocked, without a
# break) while working, then $mark; the zellij of a session started before
# the field was added doesn't report it
def state($mark):
  (if .state == "Working" then .working_since_ms else null end) as $since
  | {
    text: ((if .state == "Blocked" then .kind // .state else .state end | ascii_downcase)
      + (if $since then "({})" else "" end) + $mark + (.progress | if . then " \(.)%" else "" end)),
    style: ({Blocked: "error", Error: "error", Working: "on_surface"}[.state] // "outline")
  }
  + if $since then {since: ($since / 1000 | floor)} else {} end;

def host:
  (.hardware // {}) as $hw
  | (.zellij // []) as $z
  | {
    cells: [
      ($hw.power | select(. == "quiet") | {text: "quiet", style: "error"}),
      ($hw.gpu // [] | .[] | select(. == "active") | {text: "dgpu", style: "error"}),
      (select($hw.vm) | {text: "dgpu(vm)", style: "error"}),
      ($hw.battery // [] | .[] | {text: "\(.)%", style: "outline"})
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
        (.desc | select(.) | {text: ., style: "on_surface_variant", width: 50, prose: true})
      ]}]
      + ([$hw.gpuprocs // [] | .[] | {cells: [{text: ., style: "on_surface_variant"}]}]
        | if . != [] then [{cells: [{text: "dgpu"}], children: .}] end)
      + (.sessions // [] | reports($z) | map(.spawned = (.origin != null) | .origin //= .cwd) | group_by(.origin) | map({
        key: .[0].origin,
        cells: [{
          text: (.[0].origin | project),
          style: (if any(.status.state | IN("Working", "Blocked")) then "primary" else "outline" end)
        }],
        children: (map(.cwd) as $cwds | map(
          .cwd as $cwd
          | (if .lock != "" and ($cwds | map(select(. == $cwd)) | length > 1) then "*" else "" end) as $lock
          | {key: .pane, cells: [
            {text: ((if .cwd != .origin then "\(.project):" else "" end) + (.id // "-")), style: "outline"},
            # just the mark without a report, to keep the status line's cells in their columns
            (.status | if . then state($lock) else {text: $lock} end),
            (.context | select(.) | {
              text: "\(.total_input_tokens / 1000 | round)/\(.context_window_size / 1000 | round) kT",
              style: "outline"
            }),
            (.title | select(.) | {text: ., prose: true}),
            (.status.msg | select(.) | {text: ., style: "on_surface_variant", prose: true})
          ],
          blocker: (if .spawned then null
            elif .status.state == "Error" then {text: (.status.msg // "failed"), style: "error"}
            elif .blocker and .status.state != "Working" then {text: .blocker}
            else null end),
          children: (.tasks | map({cells: [state(""), {text: (.title // .id), style: "on_surface_variant"}]}))}
        ))
      }))
    )
  };
