local root = vim.fn.getcwd()
package.path = table.concat({
  root .. "/lua/?.lua",
  root .. "/lua/?/init.lua",
  root .. "/tests/?.lua",
  package.path,
}, ";")

local harness = require("support.harness")

local function flush_events()
  local done = false
  vim.schedule(function()
    done = true
  end)
  assert(vim.wait(1000, function()
    return done
  end))
end

local function fixture()
  vim.cmd.enew({ bang = true })
  vim.bo.filetype = "markdown"
  vim.api.nvim_set_current_line("Original text")
  local engine = { focused = false }
  require("refine.frontend").focused = function()
    return engine.focused
  end
  local writes = {}
  function engine:connect(_, connected)
    connected(nil, {
      server_epoch = "test",
      run_resumed = false,
      capabilities = { "com.runjuu.refine.editor-focus.v1" },
      events = function(_, receive)
        self.receive = receive
      end,
      close = function() end,
      send = function(_, command, _, sent)
        writes[#writes + 1] = command
        sent(nil)
      end,
    })
  end
  local controller = require("refine.controller").new({
    has_ui = function()
      return true
    end,
    is_macos = function()
      return true
    end,
    notify_once = function() end,
    launch = function()
      error("unexpected app launch")
    end,
    transport_factory = function()
      return engine
    end,
  })
  return controller, engine, writes
end

harness.test("a manual check retries verification and sends its selection only after a grant", function()
  local controller, engine, writes = fixture()
  controller:reconcile()
  local ok, reason = controller:check()
  harness.equal(false, ok)
  harness.equal("focus_unverified", reason)
  harness.equal({}, writes)

  engine.focused = true
  local intent = { selection = { sourceId = "document", range = { location = 0, length = 8 } } }
  harness.equal(true, controller:check(intent))
  harness.equal(1, #writes)
  harness.equal("openDocument", writes[1].type)
  local revision = writes[1].snapshot.revision
  local function event(sequence, value)
    engine.receive({ type = "event", epoch = "test", sequence = sequence, event = value })
  end
  event(1, { type = "documentAccepted", revision = revision })
  local visit = writes[#writes].visitId
  event(2, { type = "checkFocus", phase = "challenge", visitId = visit, revision = revision, challengeId = "ask" })
  harness.equal("confirm", writes[#writes].phase)
  event(3, { type = "checkFocus", phase = "granted", visitId = visit, revision = revision, grantId = "grant" })
  harness.equal({ type = "requestCheck", grantId = "grant", revision = revision, intent = intent }, writes[#writes])
end)

harness.test("a manual check cannot resume a suspended editor", function()
  local controller, engine, writes = fixture()
  controller:reconcile()
  controller:suspend_view()
  engine.focused = true
  harness.equal(false, controller:check())
  harness.equal({}, writes)
end)

harness.test("FocusGained retries an unverified startup without a preceding FocusLost", function()
  local controller, engine, writes = fixture()
  require("refine.commands").register({ controller = controller, lifecycle = true })
  flush_events()
  harness.equal("focus_unverified", controller:status().reason)
  vim.api.nvim_set_current_line("Latest text")
  vim.api.nvim_exec_autocmds("FocusGained", {})
  flush_events()
  harness.equal("focus_unverified", controller:status().reason)
  harness.equal({}, writes)

  engine.focused = true
  vim.api.nvim_exec_autocmds("FocusGained", {})
  flush_events()
  harness.equal(1, #writes)
  harness.equal("openDocument", writes[1].type)
  harness.equal("Latest text", writes[1].snapshot.sources[1].text)
end)

harness.run()
