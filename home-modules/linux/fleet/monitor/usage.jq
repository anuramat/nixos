# HOST/usage, as the usage publisher (see
# heavy-linux/desktop/noctalia/fleet-monitor) has it, of every host -> the
# tokens section, from the freshest usage response of each provider
# (claude: api.anthropic.com/api/oauth/usage, codex:
# chatgpt.com/backend-api/wham/usage, or {error} if the fetch failed, each
# with `at`, its time): a row per provider, followed by its rate limit
# windows, or with several of them, with a child row for each; a failed
# provider is missing from the rows, and reported in `err`; `at` is the time
# of the oldest

# a window's name, its remaining percentage, and the time left until it resets,
# or `reset` if it has since the fetch
def window($name; $used; $reset):
  [
    {text: $name, style: "on_surface_variant"},
    {text: "\(100 - $used | round)%", style: "on_surface_variant"},
    ($reset | select(.) | if . > now then {until: .} else {text: "reset", style: "outline"} end)
  ];

# a Codex window, named by its length, after an optional prefix
def codex($prefix):
  (.primary_window, .secondary_window) | select(.)
  | window($prefix + (.limit_window_seconds | if . % 86400 == 0 then "\(. / 86400)d" else "\(. / 3600)h" end);
      .used_percent; .reset_at);

def section($name; windows):
  if .error then {err: "\($name): \(.error)"}
  else [windows] | {row: (if length == 1 then {cells: [{text: $name}] + .[0]}
    else {cells: [{text: $name}], children: map({cells: .})} end)}
  end;

def usage:
  (map(.claude // empty) | max_by(.at)) as $claude
  | (map(.codex // empty) | max_by(.at)) as $codex
  | [
  ($claude | select(.) | section("claude"; .limits[]
    | window((.scope.model.display_name | strings | ascii_downcase) // {session: "5h", weekly_all: "7d"}[.kind] // .kind;
        .percent; (.resets_at | strings | .[:19] + "Z" | fromdateiso8601) // null))),
  ($codex | select(.) | section("codex"; (.rate_limit | codex("")),
    (.additional_rate_limits // [] | .[] | .limit_name as $l | .rate_limit | codex("\($l) "))))
]
| {
    at: ([$claude, $codex] | map(.at // empty) | min),
    err: (map(.err // empty) | first),
    children: map(.row // empty)
  };
