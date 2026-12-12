-- Config code for rexd (rex-plugin.toml). Loads the tuist-rex module with rexd's options.
local plugin = rexd.plugin
dofile(plugin.dir .. "/lua/tuist-rex/init.lua").setup(plugin.options or {})
