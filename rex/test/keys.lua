-- Run from rex/ with lua test/keys.lua.
local function setup(options)
  local actions, bindings = {}, {}
  rex = {
    action = function(action) actions[action.name] = true end,
    bind = function(key, name) bindings[key] = name end,
  }
  dofile("lua/tuist-rex/init.lua").setup(options)
  assert(actions.tuist_pick, "the command palette must always offer the picker")
  return bindings
end

assert(next(setup({})) == nil, "setup{} must leave client shortcuts alone")
assert(next(setup({ keys = false })) == nil)
assert(setup({ keys = true })["shift+cmd+u>o"] == "tuist_pick")

local custom = setup({ keys = { sim = "ctrl+alt+s" } })
assert(custom["ctrl+alt+s"] == "tuist_sim")
assert(custom["shift+cmd+u>s"] == nil)
assert(custom["shift+cmd+u>o"] == "tuist_pick")
