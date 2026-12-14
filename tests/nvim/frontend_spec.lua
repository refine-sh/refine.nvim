local root = vim.fn.getcwd()
package.path =
  table.concat({ root .. "/lua/?.lua", root .. "/lua/?/init.lua", root .. "/tests/?.lua", package.path }, ";")

local harness = require("support.harness")
local frontend = require("refine.frontend")

harness.test("uses explicit recognized frontend identity", function()
  harness.equal({ id = "kitty" }, frontend.detect("kitty"))
end)

harness.test("omits automatic identity without exactly one UI", function()
  harness.equal(nil, frontend.detect("auto"))
end)

harness.test("never treats a configured frontend as focus evidence in a headless session", function()
  harness.equal(false, frontend.focused({ id = "kitty" }))
end)

harness.test("requires current terminal, tab, pane and foreground process together", function()
  local saved_env = vim.env
  local saved_uis = vim.api.nvim_list_uis
  local saved_channel = vim.api.nvim_get_chan_info
  local saved_system = vim.system
  local pane = {
    id = 8,
    is_focused = true,
    foreground_processes = { { pid = 42 } },
  }
  local tab = { is_focused = true, windows = { pane } }
  local window = { is_focused = true, tabs = { tab } }
  local uis = { { chan = 1, stdin_tty = true, stdout_tty = true } }
  local tmux = "attached,focused|focus,title|1|%9|1|1|0|/dev/ttys002|0|0|root|xterm-kitty|1|0"
  local tty = "42 42 ttys002"
  local settings = { KITTY_WINDOW_ID = "8", KITTY_LISTEN_ON = "unix:/tmp/test.sock" }
  vim.env = settings
  vim.api.nvim_list_uis = function()
    return uis
  end
  vim.api.nvim_get_chan_info = function()
    return { stream = "stdio", client = { name = "nvim-tui", attributes = { pid = 42 } } }
  end
  vim.system = function(command)
    return {
      wait = function()
        local out = vim.json.encode({ window })
        if command[1] == "tmux" then
          out = tmux
        elseif command[1] == "/bin/ps" then
          out = tty
        end
        return { code = 0, stdout = out }
      end,
    }
  end
  local function focused()
    return frontend.focused({ id = "kitty" })
  end
  local ok, err = pcall(function()
    harness.equal(true, focused())
    window.is_focused = false
    harness.equal(false, focused())
    window.is_focused = true
    tab.is_focused = false
    harness.equal(false, focused())
    tab.is_focused = true
    pane.id = 9
    harness.equal(false, focused())
    pane.id = 8
    pane.foreground_processes[1].pid = 41
    harness.equal(false, focused())
    pane.foreground_processes[1].pid = 42
    settings.KITTY_LISTEN_ON = "tcp:127.0.0.1:9101"
    harness.equal(false, focused())
    settings.TMUX = "/tmp/test.sock,7,0"
    settings.TMUX_PANE = "%9"
    harness.equal(true, focused())
    tty = "42 100 ttys002"
    harness.equal(false, focused())
    tty = "42 42 ttys002"
    tmux = tmux:gsub(",focused", "")
    harness.equal(false, focused())
    tmux = tmux:gsub("attached", "attached,focused"):gsub("%%9", "%%8")
    harness.equal(false, focused())
    uis[2] = { chan = 2 }
    harness.equal(false, focused())
  end)
  vim.env, vim.api.nvim_list_uis, vim.api.nvim_get_chan_info, vim.system =
    saved_env, saved_uis, saved_channel, saved_system
  assert(ok, err)
end)

harness.run()
