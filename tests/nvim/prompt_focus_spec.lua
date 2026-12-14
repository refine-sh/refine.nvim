local root = vim.fn.getcwd()
package.path = table.concat({
  root .. "/lua/?.lua",
  root .. "/lua/?/init.lua",
  root .. "/tests/?.lua",
  package.path,
}, ";")

local harness = require("support.harness")
local events = {}
local controller = {
  reconcile = function() end,
  suspend_view = function()
    table.insert(events, "suspend")
  end,
  resume_view = function()
    table.insert(events, "resume")
  end,
  check = function()
    table.insert(events, "check")
    return true
  end,
}
require("refine.commands").register({ controller = controller, lifecycle = true })

local function feed(keys)
  events = {}
  vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false)
  local done = false
  vim.schedule(function()
    done = true
  end)
  assert(vim.wait(1000, function()
    return done
  end))
  return events
end

harness.test("backward search suspends checks until the prompt closes", function()
  harness.equal({ "suspend", "resume" }, feed("?abc<Esc>"))
end)

harness.test("expression prompts suspend checks without interrupting colon commands", function()
  harness.equal({ "suspend", "resume" }, feed("i<C-R>=1<Esc><Esc>"))
  harness.equal({ "suspend", "resume" }, feed("/<C-R>=1<CR><Esc>"))
  harness.equal({ "check" }, feed(":RefineCheck<CR>"))
end)

harness.test("leaving a prompt after losing focus waits for FocusGained", function()
  vim.keymap.set("c", "<F5>", function()
    vim.api.nvim_exec_autocmds("FocusLost", {})
  end)
  local during_blur = feed("/<F5><Esc>")
  harness.equal(false, vim.tbl_contains(during_blur, "resume"))
  vim.api.nvim_exec_autocmds("FocusGained", {})
  assert(vim.wait(1000, function()
    return vim.tbl_contains(events, "resume")
  end))
end)

harness.run()
