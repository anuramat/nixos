-- desktop widget: renders the sections of `fleet --json` (see default.nix), rerun every few seconds; click a section,
-- or a row with rows below it, to fold or unfold those, middle-click it to fold or unfold everything below them
-- instead, and right-click a section to refresh it; a click on a row with nothing below it goes to its parent
local FONT_SIZE = noctalia.getConfig("font_size")
-- sizes below are given for noctalia's default 14px font and scale with FONT_SIZE
local SCALE = FONT_SIZE / 14
-- the rows are laid out in characters (see layout.luau), so a character's width only decides how many fit in the
-- card: the font is stylix's monospace one, Monaspace, 0.6em per character, plus a device pixel that the rendering
-- may round it up by
local ADVANCE = 0.6 * FONT_SIZE + 1
-- marks folded sections
local GUTTER = "+ "
local FLEET, LOCAL_HOST = "@fleet@", "@localHost@"
-- in ms; it probes the current host, and reads the cached rest
local INTERVAL = 5000
local layout = require("./layout.luau")

-- the logical size of the widget's output
local function outputSize()
  for _, o in noctalia.outputs() do
    if o.name == desktopWidget.outputName() then return o.width, o.height end
  end
  return 0, 0
end

local function label(text, color, props)
  props = props or {}
  props.text, props.color, props.fontSize = text, color, FONT_SIZE
  return ui.label(props)
end

-- what's folded, by path (see layout.luau), shared by every widget instance: `own[path]` is whether the element is,
-- as set by a click on it, and `below[path]` whether the ones below it are, as set by a middle-click on it; the rest
-- are unfolded
local folds = noctalia.state.get("folds") or { own = {}, below = {} }

local function parent(path) return path:match("^(.*)/") end

-- whether the elements below the one at `path` are folded, unless clicked
local function foldedBelow(path)
  while path do
    if folds.below[path] ~= nil then return folds.below[path] end
    path = parent(path)
  end
  return false
end

local function folded(path)
  if folds.own[path] ~= nil then return folds.own[path] end
  return foldedBelow(parent(path))
end

-- click handlers for the element at `path`, or nothing without one, as for a section's header, whose clicks go to
-- the section: a click folds or unfolds the element, and a middle-click everything below it, also what shows up
-- there later, which forgets the clicks there
local function handlers(path)
  if not path then return {} end
  return {
    onClick = function()
      local own = table.clone(folds.own)
      own[path] = not folded(path)
      noctalia.state.set("folds", { own = own, below = folds.below })
    end,
    onMiddleClick = function()
      local t = { own = {}, below = {} }
      for k, m in folds do
        for p, v in m do
          if p:sub(1, #path + 1) ~= path .. "/" then t[k][p] = v end
        end
      end
      t.below[path] = not foldedBelow(path)
      noctalia.state.set("folds", t)
    end,
  }
end

-- layout.luau's pieces, side by side
local function row(pieces)
  local t = {}
  for _, p in pieces do table.insert(t, label(p[1], p[2], p[3] and { fontWeight = "semibold" } or nil)) end
  local props = handlers(pieces[1].path)
  props.align = "start"
  return ui.row(props, t)
end

local sections, due, fetching = {}, 0, false

local function fetch()
  due, fetching = noctalia.nowMs() + INTERVAL, true
  noctalia.runAsync(FLEET .. " --json", function(r)
    fetching = false
    sections = noctalia.json.decode(r.stdout) or sections
    update()
  end, INTERVAL)
end

-- names of the sections being refreshed
local busy = {}

-- a section in `room` characters
local function section(s, now, room)
  local props = handlers(s.name)
  props.align, props.key = "start", s.name
  -- the local host is probed on every fetch, so it needs neither a refresh time nor right-clicks
  if s.name ~= LOCAL_HOST then
    function props.onRightClick()
      busy[s.name] = true
      noctalia.runAsync(`{FLEET} refresh {s.name}`, function()
        busy[s.name] = nil
        fetch()
      end, 60000)
      update()
    end
  end
  local header, rows = layout.section(s, now, room - #GUTTER, busy[s.name], folded)
  local children = { row(header) }
  for _, r in rows do table.insert(children, row(r)) end
  -- the gutter's `+` is transparent while the section is unfolded, so that folding it doesn't shift it
  return ui.row(props, {
    label(GUTTER, "outline", { opacity = folded(s.name) and 1 or 0 }),
    ui.column({ gap = 4 * SCALE }, children),
  })
end

-- called every second (the desktop widget default), which keeps the times current
function update()
  if not fetching and noctalia.nowMs() >= due then fetch() end
  -- a scroll view only sizes right when its parent hands it an exact size, so the card has a fixed one, filled by it
  local w, h = outputSize()
  w, h = noctalia.getConfig("width") * w, noctalia.getConfig("height") * h
  local padding = 12 * SCALE
  local children, now = {}, noctalia.nowMs() // 1000
  for _, s in sections do table.insert(children, section(s, now, (w - 2 * padding) // ADVANCE)) end
  desktopWidget.render(ui.column({ padding = padding, radius = 12 * SCALE, fill = "surface/0.8", width = w, height = h },
    { ui.scroll({ gap = 12 * SCALE, flexGrow = 1 }, children) }))
end

noctalia.state.watch("folds", function(s)
  folds = s
  update()
end)
