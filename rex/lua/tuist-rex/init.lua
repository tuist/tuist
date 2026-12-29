-- tuist-rex for Rex: Tuist Mac and Linux sandboxes, and a live iOS simulator, in a pane beside your agent.
--
-- The tuist-rex program does the work with the Tuist CLI (and its sign-in); this module adds
-- the actions that open its panes.
--
-- In ~/.config/rex/init.lua (the installer adds this line, with your home folder):
--
--   dofile("/Users/you/.local/share/tuist-rex/app/lua/tuist-rex/init.lua").setup{}
--
-- With rexd:   rexd install ./rex   (from a checkout of tuist/tuist; rex-plugin.toml is the manifest)
--
-- setup options (all optional):
--   bin      the tuist-rex program (default: bin/tuist-rex.js beside this module)
--   node     the node that runs bin, when bin is the .js file (the installer sets both, so actions
--            work even when node is only on PATH in an interactive shell)
--   account  the Tuist account handle (default: the project in the pane's folder)
--   xcode    the Xcode a new Mac boots, such as "26.1.1" (default: the server's)
--   width    the new pane's share of the row (default 0.42)
--   keys     keys for actions by short name, or false for none. The defaults are Shift-Cmd-U
--            and then a letter: O picker, M Mac, L Linux, S simulator, P pause. A table
--            overrides single keys, such as { sim = "ctrl+alt+s" }.

local M = {}

local SHELL = "com.superlogical.terminal.shell"
local TERMINAL = "com.superlogical.terminal"

local DEFAULT_KEYS = {
  pick = "shift+cmd+u>o",
  mac = "shift+cmd+u>m",
  linux = "shift+cmd+u>l",
  sim = "shift+cmd+u>s",
  pause = "shift+cmd+u>p",
}

-- The package root, two folders above this file, so the actions run the program beside it.
local ROOT = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/lua/[^/]+/[^/]+$") or "."

M.options = { bin = ROOT .. "/bin/tuist-rex.js", node = "node", width = 0.42, keys = DEFAULT_KEYS }

-- The installer records which node to run in paths.lua, since a login shell may not have it on PATH.
do
  local data = os.getenv("XDG_DATA_HOME") or ((os.getenv("HOME") or "") .. "/.local/share")
  local ok, paths = pcall(dofile, data .. "/tuist-rex/paths.lua")
  -- After a Node upgrade removed that node, keep the one on the login shell's PATH.
  if ok and type(paths) == "table" and paths.node and pcall(function() assert(io.open(paths.node, "r")):close() end) then
    M.options.node = paths.node
  end
end

local function fail(message)
  error("tuist-rex: " .. tostring(message), 0)
end

-- The focused terminal's folder, so the sandbox's account follows that folder's Tuist project.
local function cwd_of(ctx)
  if not ctx.block_id then return nil end
  local ok, result = pcall(rex.block.call, TERMINAL, "pwd", { block_id = ctx.block_id })
  if ok and type(result) == "table" then
    local value = result.pwd or result.cwd or result.path or result.url
    if type(value) == "string" and value ~= "" then
      value = value:gsub("^file://[^/]*", "")
      return (value:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
    end
  end
  ok, result = pcall(rex.block.call, TERMINAL, "process", { block_id = ctx.block_id })
  if ok and type(result) == "table" and type(result.foreground) == "table" then
    local value = result.foreground.cwd
    if type(value) == "string" and value ~= "" then return value end
  end
  return nil
end

-- Runs tuist-rex through a login shell, so it finds node, tuist and ssh on the user's PATH.
local function command(args)
  local shell = os.getenv("SHELL") or "/bin/zsh"
  -- fish names the arguments after -c $argv and rejects "$@".
  local script = shell:match("fish$") and "exec $argv" or 'exec "$@"'
  local argv = { shell, "-lc", script, "tuist-rex" }
  if M.options.account then
    argv[#argv + 1] = "env"
    argv[#argv + 1] = "TUIST_REX_ACCOUNT=" .. M.options.account
  end
  if M.options.node and M.options.bin:match("%.js$") then argv[#argv + 1] = M.options.node end
  argv[#argv + 1] = M.options.bin
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return argv
end

-- A pane to the right of the focused one running `tuist-rex ARGS`. Focus stays where it was.
local function pane(ctx, args, label)
  local block = { flavor = SHELL, label = label, options = { command = command(args), cwd = cwd_of(ctx) } }
  local result, err
  if ctx.block_id then
    result, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      ratio = 1 - M.options.width,
      focus = false,
      layout = { block = block },
    }
  else
    result, err = rex.session.new_window{ layout = { block = block }, window_label = label, focus = false }
  end
  if result == nil then fail(err) end
  return { block_id = result.block_ids and result.block_ids[1] }
end

local function with_xcode(args)
  if M.options.xcode then
    args[#args + 1] = "--xcode"
    args[#args + 1] = M.options.xcode
  end
  return args
end

function M.mac(ctx) return pane(ctx, with_xcode({ "mac" }), "tuist mac") end
function M.linux(ctx) return pane(ctx, { "linux" }, "tuist linux") end
function M.sim(ctx, args) return pane(ctx, (args and args.sandbox) and { "sim", args.sandbox } or { "sim" }, "simulator") end
function M.shell(ctx, args)
  if not (args and args.sandbox) then fail("pass sandbox=ID") end
  return pane(ctx, { "shell", args.sandbox }, "tuist")
end

function M.pause(ctx)
  local h, err = rex.exec.start(command({ "pause", "--all" }), { detach = true })
  if h == nil then fail(err) end
  return { pausing = true }
end

-- The sandboxes tuist-rex created that are running or paused, as `id platform status name` lines.
local function known()
  local items = {}
  local r = rex.exec(command({ "list" }), { timeout = 20 })
  if not (r and r.ok) then return items end
  for line in (r.stdout or ""):gmatch("[^\n]+") do
    local id, platform, status, name = line:match("^(%S+)\t(%S+)\t(%S+)\t?(.*)$")
    if id and status ~= "failed" then
      local mac = platform == "darwin" or platform == "macos"
      local title = (name ~= "" and name or id:sub(1, 8)) .. (mac and " (Mac)" or " (Linux)")
      items[#items + 1] = { id = "shell:" .. id, title = "Shell in " .. title, subtitle = status, icon = "terminal" }
      if mac then
        items[#items + 1] = { id = "sim:" .. id, title = "Simulator of " .. title, subtitle = status, icon = "server" }
      end
    end
  end
  return items
end

function M.pick(ctx)
  local items = {
    { id = "mac", title = "New Mac sandbox", subtitle = "A shell on a Tuist Mac with Xcode, beside this pane", icon = "plus" },
    { id = "linux", title = "New Linux sandbox", subtitle = "A shell on a Tuist Linux sandbox, beside this pane", icon = "plus" },
    { id = "sim", title = "Simulator", subtitle = "The newest Mac's iOS simulator, live and touchable", icon = "server" },
    { id = "pause", title = "Pause all of mine", subtitle = "Pause the sandboxes tuist-rex created", icon = "gear" },
  }
  for _, item in ipairs(known()) do items[#items + 1] = item end
  local choice = rex.ui.pick{ title = "Tuist", placeholder = "Sandbox", items = items }
  if choice == nil then return end
  local kind, id = choice:match("^(%a+):(.+)$")
  if kind then return M[kind](ctx, { sandbox = id }) end
  return M[choice](ctx)
end

local ACTIONS = {
  { "pick", "Tuist: Sandbox…", "Pick a new or running Tuist sandbox to open beside this pane" },
  { "mac", "Tuist: Open a Mac Sandbox", "Create a Tuist Mac sandbox and open a shell in it beside this pane" },
  { "linux", "Tuist: Open a Linux Sandbox", "Create a Tuist Linux sandbox and open a shell in it beside this pane" },
  { "sim", "Tuist: Show the Simulator", "Show a Mac sandbox's iOS simulator, live and touchable, beside this pane", { sandbox = "string?" } },
  { "shell", "Tuist: Open a Shell in a Sandbox", "Open a shell in an existing Tuist sandbox beside this pane", { sandbox = "string" } },
  { "pause", "Tuist: Pause All of Mine", "Pause every sandbox tuist-rex created; files and installed apps stay" },
}

function M.setup(opts)
  opts = opts or {}
  for k, v in pairs(opts) do M.options[k] = v end
  for _, a in ipairs(ACTIONS) do
    local short, title, description, args = a[1], a[2], a[3], a[4]
    rex.action{
      name = "tuist_" .. short,
      title = title,
      description = description,
      category = "Tuist",
      keywords = "tuist sandbox mac linux simulator iphone xcode cloud",
      args = args,
      run = function(ctx, args_) return M[short](ctx, args_ or {}) end,
    }
  end
  if opts.keys ~= nil and opts.keys ~= false then
    local keys = {}
    for k, v in pairs(DEFAULT_KEYS) do keys[k] = v end
    if type(opts.keys) == "table" then for k, v in pairs(opts.keys) do keys[k] = v end end
    M.options.keys = keys
  end
  if M.options.keys then
    for short, key in pairs(M.options.keys) do
      if key and key ~= "" then rex.bind(key, "tuist_" .. short) end
    end
  end
  return M
end

return M
