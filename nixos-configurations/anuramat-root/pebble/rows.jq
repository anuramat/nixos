# the fleet monitor's sections (see
# home-modules/heavy-linux/desktop/noctalia/fleet-monitor) -> what the watchapp
# shows, a string of records, each ended by \u001e, in which \u001f separates
# the row's text from its note: a section's header, whose text starts with `#`,
# followed by its rows, whose text starts with their kind: `!` has an error,
# `-` is muted, and ` ` is neither; the sessions that are stuck until the user
# acts, on any online host, come first, each with what it needs, as a section that
# is always there, so that they don't shift the indices of the others, then the
# online hosts, the rest, and the offline ones, with just a header
# usage: jq -r -f rows.jq

# seconds -> the two largest units: 1d2h, 1h2m, 2m, 3s
def duration:
  floor
  | if . < 60 then "\(.)s"
    elif . < 3600 then "\(. / 60 | floor)m"
    elif . < 86400 then "\(. / 3600 | floor)h\(. % 3600 / 60 | floor)m"
    else "\(. / 86400 | floor)d\(. % 86400 / 3600 | floor)h" end;

# a cell -> its {text, style, prose}, like layout.luau's cellText
def cell:
  {style, prose} + if .since then
    (now - .since | duration) as $d
    | if .text then {text: (.text | sub("\\{\\}"; $d))} else {text: $d, style: "outline"} end
  elif .until then
    (.until - now) as $left
    | if $left >= 0 then {text: ($left | duration), style: "outline"}
      else {text: "+\(-$left | duration)", style: "error"} end
  else {text} end
  | .text |= (gsub("[[:cntrl:]]+"; " ") | .[:200]);

def line: map(.text) | join(" ");

# a node -> its rows, {kind, text, note}: one with a single cell is just a
# group, whose name goes before its children's; otherwise, the children are
# lines of its note, after its prose
def rows($groups):
  [.cells[] | cell | select(.text != "")] as $cells
  | if .children and ($cells | length) == 1 then .children[] | rows($groups + $cells)
    else ($cells | map(select(.prose | not))) as $main
    | {
      kind: (if any($main[]; .style == "error") then "!"
        elif all($main[]; .style == "outline") then "-"
        else " " end),
      text: ($groups + $main | line),
      note: ([($cells[] | select(.prose).text), (.children // [] | .[] | [.cells[] | cell] | line)] | join("\n"))
    } end;

map(. + {rows: (if .offline then [] else
  [(.err | select(.) | {kind: "!", text: ., note: ""}), (.children // [] | .[] | rows([]))] end)})
| [.[] | select(.offline | not) | .name as $host
  | .children // [] | .[] | .cells[0] as $project
  | .children // [] | .[] | select(.blocker)
  | (.blocker | cell) as $blocker
  | {
    kind: (if $blocker.style == "error" then "!" else " " end),
    text: ([$project, .cells[0], {text: ($host | ltrimstr("anuramat-"))}] | line),
    note: $blocker.text
  }] as $blocked
| [
    {kind: "#", text: "needs you: \($blocked | length)"},
    $blocked[],
    (sort_by(.offline == true)[]
      | {kind: "#", text: ([.name, (.cells // [] | .[] | cell.text), (select(.offline) | "offline"),
          (.at | select(.) | now - . | duration)] | join(" "))},
        .rows[])
  ]
| map("\(.kind)\(.text)\u001f\(.note // "")\u001e")
# what fits in the app's inbox, 8200 bytes with the rest of the message
| [foreach .[] as $r (0; . + ($r | utf8bytelength); select(. < 8000) | $r)] as $fit
| ($fit | add) + (length - ($fit | length) | if . > 0 then "-\(.) more\u001f\u001e" else "" end)
