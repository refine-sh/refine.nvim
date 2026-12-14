local integration = require("refine.integration")
local capability = "com.runjuu.refine.editor-focus.v1"
local selection = { selection = { sourceId = "document", range = { location = 0, length = 2 } } }

local function snapshot(revision)
  return {
    revision = revision,
    sources = { { sourceId = "document", text = "an error " .. revision, sourceSyntax = "plainText" } },
  }
end

local function fixture(focused)
  local f = { focused = focused ~= false, connections = {}, timers = {}, errors = {}, applied = 0 }
  local host = {}
  function host:observe(emit)
    f.emit = emit
    f:edit("one")
  end
  function host:present(value, actions, done)
    f.view = value
    f.actions = actions
    done(nil)
  end
  function host:editor_focus()
    return f.focused, "focus_unverified"
  end
  function host:apply(_, done)
    f.applied = f.applied + 1
    f.finish_apply = done
  end
  function f:edit(revision)
    self.revision = revision
    self.emit({ type = "snapshot", snapshot = snapshot(revision) })
    self.emit({
      type = "attentionChanged",
      revision = revision,
      attention = { sourceId = "document", caretOffset = 1, visibleRanges = {} },
    })
  end
  function f:manual(is_current)
    self.emit({ type = "checkRequested", revision = self.revision, intent = selection, is_current = is_current })
  end
  function f:focus(value)
    self.focused = value
    self.emit({ type = "focusChanged", focused = value })
  end
  local engine = {}
  function engine:connect(_, done)
    local connection = { writes = {} }
    function connection:receive(on_frame, on_end)
      self.receive_frame, self.disconnect = on_frame, on_end
    end
    function connection:send(value, written)
      if value.type == "hello" then
        assert_truthy(vim.tbl_contains(value.capabilities, capability))
        written(nil)
        self.receive_frame({
          type = "welcome",
          protocol = { major = 1, minor = 0 },
          serverEpoch = "epoch",
          runResumed = #f.connections > 1 and not f.lost_run,
          limits = { maxFrameBytes = 8388608, maxSources = 2, maxSourceBytes = 1048576 },
          capabilities = f.capabilities or { capability },
        })
      else
        self.writes[#self.writes + 1] = vim.deepcopy(value)
        written(nil)
      end
    end
    function connection:close()
      self.closed = true
    end
    f.connections[#f.connections + 1] = connection
    f.connection = connection
    f.writes = connection.writes
    f.sequence = 0
    done(nil, connection)
  end
  function f:last()
    return self.writes[#self.writes].command
  end
  function f:sent()
    return vim.tbl_map(function(value)
      return value.command.phase or value.command.type
    end, self.writes)
  end
  function f:event(event, cause)
    self.sequence = self.sequence + 1
    self.connection.receive_frame({
      type = "event",
      sequence = self.sequence,
      epoch = "epoch",
      causeCommandId = cause,
      event = event,
    })
    assert_equal({}, self.errors)
  end
  function f:accept(revision)
    self:event({ type = "documentAccepted", revision = revision or self.revision })
  end
  function f:signal(phase, fields)
    self:event(vim.tbl_extend("force", {
      type = "checkFocus",
      phase = phase,
      visitId = self.visit,
    }, fields or {}))
  end
  function f:challenge()
    self.visit = self:last().visitId
    self:signal("challenge", { revision = self.revision, challengeId = "challenge-" .. self.sequence })
  end
  function f:grant(id)
    self:signal("granted", { revision = self.revision, grantId = id or "grant" })
  end
  function f:display(id, grant, cause)
    self:event({
      type = "presentationContentReplaced",
      checkId = id,
      grantId = grant,
      content = {
        documentRevision = self.revision,
        status = "checking",
        appearance = integration.DEFAULT_PRESENTATION_APPEARANCE,
        interaction = integration.DEFAULT_PRESENTATION_INTERACTION,
        suggestions = {},
      },
    }, cause)
  end
  function f:offer()
    self:accept()
    self:challenge()
    self:grant()
    self:event({
      type = "presentationContentReplaced",
      checkId = "full",
      grantId = "grant",
      content = {
        documentRevision = self.revision,
        status = "complete",
        coverage = "full",
        appearance = integration.DEFAULT_PRESENTATION_APPEARANCE,
        interaction = integration.DEFAULT_PRESENTATION_INTERACTION,
        suggestions = {
          {
            id = "fix",
            sourceId = "document",
            kind = "grammar",
            attribution = { languageDisplayName = "English", textDirection = "ltr", checkModelDisplayName = "Local" },
            activationRange = { location = 0, length = 2 },
            highlightRanges = { { location = 0, length = 2 } },
            diff = { { kind = "delete", text = "an" }, { kind = "insert", text = "a" } },
            availableActions = { "apply" },
          },
        },
      },
    })
    self.actions.apply("fix", function(outcome)
      self.outcome = outcome.status
    end)
    assert_equal("grant", self:last().grantId)
    self.action = self:last().actionId
  end
  function f:dispatch()
    self:event({
      type = "applyRequested",
      actionId = self.action,
      transactionId = "txn",
      request = {
        expectedRevision = "one",
        sourceId = "document",
        edits = { { range = { location = 0, length = 2 }, expectedText = "an", replacement = "a" } },
      },
    })
  end
  local transport = require("refine.transport").new({
    client = { id = "refine-neovim", version = "1", host = "neovim" },
    capabilities = { capability },
    endpoint_locator = {
      locate = function(_, done)
        done(nil, { socketPath = "/private/tmp/server.sock", launchToken = "secret", serverEpoch = "epoch" })
      end,
    },
    connector = engine,
  })
  local runtime = integration.new({
    engine_port = transport,
    delay = function(milliseconds, callback)
      f.timers[callback] = milliseconds
      return function()
        f.timers[callback] = nil
      end
    end,
  })
  function f:tick()
    local timers = self.timers
    self.timers = {}
    for callback in pairs(timers) do
      callback()
    end
  end
  f.handle = runtime:run({
    host = host,
    on_error = function(err)
      table.insert(f.errors, err)
    end,
  })
  assert_equal({}, f.errors)
  return f
end

describe("negotiated editor focus", function()
  it("rechecks local focus before claiming a delayed acknowledgment", function()
    local f = fixture()
    f.focused = false
    f:accept()
    assert_equal({ "openDocument" }, f:sent())
    assert_equal(true, f.connection.closed)
  end)

  it("requires a fresh grant after an edit while awaiting confirmation", function()
    local f = fixture()
    f:manual()
    f:accept()
    f:challenge()
    local visit = f.visit
    f:edit("new")
    f:accept()
    assert_equal(visit, f:last().visitId)
    f:signal("granted", { revision = "one", grantId = "before" })
    assert_equal("claim", f:last().phase)
    f:challenge()
    assert_equal(nil, f:last().reservedCommandId)
    f:grant("after")
    f:manual()
    assert_equal("after", f:last().grantId)
  end)

  it("ignores extra focus fields but rejects fields from another phase", function()
    local wire = require("refine.transport.wire")
    local challenge = { type = "checkFocus", phase = "challenge", visitId = "v", revision = "one", challengeId = "c" }
    local message = { type = "event", sequence = 1, epoch = "e", event = vim.deepcopy(challenge) }
    message.event.extension = { vendor = "known" }
    assert_equal(challenge, wire.decode_event(message, { capability }).event)
    message.event.grantId = "g"
    assert_raises(nil, function()
      wire.decode_event(message, { capability })
    end)
    local claim = { type = "editorFocus", phase = "claim", visitId = "v", revision = "one", extension = true }
    wire.validate_command(claim, { capability })
    claim.reservedCommandId = "request"
    assert_raises(nil, function()
      wire.validate_command(claim, { capability })
    end)
  end)

  it("refuses focus frames and grants without negotiation", function()
    local wire = require("refine.transport.wire")
    assert_raises(nil, function()
      wire.validate_command({ type = "editorFocus", phase = "claim", visitId = "v", revision = "one" })
    end)
    assert_raises(nil, function()
      wire.validate_command({ type = "requestCheck", revision = "one", grantId = "g" })
    end)
    assert_raises(nil, function()
      wire.validate_command({ type = "requestCheck", revision = "one" }, { capability })
    end)
    assert_raises(nil, function()
      wire.decode_event({
        type = "event",
        sequence = 1,
        epoch = "e",
        event = { type = "checkFocus", phase = "revoked", visitId = "v" },
      })
    end)
  end)

  it("requires a presentation grant exactly when editor focus is active", function()
    local wire = require("refine.transport.wire")
    local message = {
      type = "event",
      sequence = 1,
      epoch = "epoch",
      event = {
        type = "presentationContentReplaced",
        checkId = "check",
        content = {
          documentRevision = "one",
          status = "checking",
          appearance = integration.DEFAULT_PRESENTATION_APPEARANCE,
          interaction = integration.DEFAULT_PRESENTATION_INTERACTION,
          suggestions = {},
        },
      },
    }
    assert_equal(message, wire.decode_event(message, {}))
    assert_raises(nil, function()
      wire.decode_event(message, { capability })
    end)
    message.event.grantId = "grant"
    assert_equal(message, wire.decode_event(message, { capability }))
    assert_raises(nil, function()
      wire.decode_event(message, {})
    end)
  end)

  it("retires an expired reservation and ignores its delayed interruption after a second request", function()
    local f = fixture()
    f:accept()
    f:manual()
    f:challenge()
    local old = f:last().reservedCommandId
    f:signal("interrupted", { requestId = old })
    f:grant()
    assert_equal("confirm", f:last().phase)
    f:manual()
    local new = f.writes[#f.writes].id
    assert_truthy(new ~= old)
    f:display("fresh", "grant", new)
    f:signal("interrupted", { requestId = old })
    assert_equal("checking", f.view.state.type)
    f:signal("interrupted", { requestId = new })
    assert_equal("pending", f.view.state.type)
    f:display("fresh", "grant")
    assert_equal("pending", f.view.state.type)
    f:signal("revoked", { grantId = "grant" })
    f:signal("challenge", { challengeId = "renewal", revision = "one" })
    f:grant("next")
    assert_equal("confirm", f:last().phase)
    f:display("fresh", "grant")
    assert_equal("pending", f.view.state.type)
  end)

  it("drops a stale Visual target before reservation or submission", function()
    for _, before_confirm in ipairs({ true, false }) do
      local f = fixture()
      local current = true
      f:manual(function()
        return current
      end)
      f:tick()
      f:tick()
      f:accept()
      current = not before_confirm
      f:challenge()
      local reserved = f:last().reservedCommandId
      assert_equal(current, reserved ~= nil)
      current = false
      f:grant()
      assert_equal(before_confirm and "confirm" or "withdraw", f:last().phase)
      assert_equal(reserved, f:last().reservedCommandId)
      assert_equal(false, f.view.manualPending)
    end
  end)

  it("sends the latest manual request on the original grant after withdrawing its predecessor", function()
    local f = fixture()
    f:manual()
    f:tick()
    f:tick()
    f:accept()
    f:challenge()
    local old = f:last().reservedCommandId
    assert_truthy(old)
    f:manual()
    f:grant()
    assert_equal("requestCheck", f:last().type)
    assert_truthy(f.writes[#f.writes].id ~= old)
    assert_equal("withdraw", f.writes[#f.writes - 1].command.phase)
    assert_equal(old, f.writes[#f.writes - 1].command.reservedCommandId)
  end)

  it("settles a timed out confirmation and recovers a lost acknowledgment", function()
    local f = fixture()
    f:manual()
    f:tick()
    f:tick()
    f:accept()
    f:challenge()
    local old = f:last().reservedCommandId
    assert_truthy(old)
    f:tick()
    f:tick()
    f:accept()
    f:challenge()
    assert_equal(nil, f:last().reservedCommandId)
  end)

  it("sends a stale receipt if focus disappears before a dispatched mutation starts", function()
    local f = fixture()
    f:offer()
    f.focused = false
    f:dispatch()
    assert_equal(0, f.applied)
    assert_equal("completeApply", f:last().type)
    assert_equal("rejected", f:last().outcome.status)
    f:event({ type = "actionRejected", actionId = f.action, reason = "stale" })
    assert_equal(true, f.connection.closed)
  end)

  it("reclaims an unchanged buffer if focus returns before Apply finishes", function()
    local f = fixture()
    f:offer()
    local previous = f.visit
    f:dispatch()
    f:focus(false)
    f:focus(true)
    assert_equal("release", f:last().phase)
    f.finish_apply(nil, { status = "unsupported", reason = "readOnly", snapshot = snapshot("one") })
    f:event({ type = "actionRejected", actionId = f.action, reason = "stale" })
    f:manual()
    assert_equal("replaceDocument", f:last().type)
    assert_equal("completeApply", f.writes[#f.writes - 1].command.type)
    f:accept()
    assert_equal("updateAttention", f.writes[#f.writes - 1].command.type)
    assert_equal("claim", f:last().phase)
    assert_truthy(f:last().visitId ~= previous)
    f:challenge()
    f:grant("next")
    assert_equal("requestCheck", f:last().type)
    assert_equal("next", f:last().grantId)
    assert_equal(1, f.applied)
  end)

  it("releases during Apply, recovers its receipt first and never reapplies a transaction", function()
    local f = fixture()
    f:offer()
    f:dispatch()
    f:dispatch()
    f:focus(false)
    assert_equal("release", f:last().phase)
    f.finish_apply(nil, { status = "applied", snapshot = snapshot("two") })
    assert_equal("completeApply", f:last().type)
    f.connection.disconnect()
    f:edit("three")
    f:tick()
    assert_equal({ "completeApply", "replaceDocument" }, f:sent())
    assert_equal("three", f:last().snapshot.revision)
    f:accept()
    f:dispatch()
    assert_equal("txn", f:last().transactionId)
    assert_equal(1, f.applied)
    f:event({ type = "actionCompleted", actionId = f.action })
    assert_equal(true, f.connection.closed)
    assert_equal("completed", f.outcome)
    f:focus(true)
    f:accept()
    assert_equal("claim", f:last().phase)
  end)

  it("recovers a mutation that finishes after loss and disconnection, without checking the hidden editor", function()
    local f = fixture()
    f:offer()
    f:dispatch()
    f:focus(false)
    f.connection.disconnect()
    f:edit("three")
    f.finish_apply(nil, { status = "applied", snapshot = snapshot("two") })
    f:tick()
    assert_equal({ "completeApply", "replaceDocument" }, f:sent())
    assert_equal("two", f.writes[1].command.outcome.snapshot.revision)
    assert_equal("three", f:last().snapshot.revision)
    f:accept("three")
    f:event({ type = "actionCompleted", actionId = f.action })
    assert_equal(1, f.applied)
    assert_equal(true, f.connection.closed)
  end)

  it("never reinstalls a lost visit or an unsent selection after blur or a disconnected edit", function()
    local f = fixture()
    f:accept()
    f:manual()
    f:challenge()
    local visit = f.visit
    f:focus(false)
    f:focus(true)
    f:accept()
    f:challenge()
    assert_equal(nil, f:last().reservedCommandId)
    f:signal("granted", { visitId = visit, grantId = "old", revision = "one" })
    f:display("old", "old")
    assert_equal("pending", f.view.state.type)
    f:manual()
    f.connection.disconnect()
    f:edit("two")
    f.lost_run = true
    f:tick()
    assert_equal("openDocument", f:last().type)
    f:accept()
    f:challenge()
    assert_equal(nil, f:last().reservedCommandId)
  end)

  it("waits for the current acceptance, reserves a distinct ID and submits one selection after grant", function()
    local f = fixture()
    f:edit("two")
    f:edit("three")
    f:manual()
    assert_equal({ "openDocument" }, f:sent())
    f:accept("one")
    assert_equal("three", f:last().snapshot.revision)
    f:accept("two")
    assert_equal({ "openDocument", "replaceDocument" }, f:sent())
    f:accept()
    assert_equal({ "openDocument", "replaceDocument", "updateAttention", "claim" }, f:sent())
    f:challenge()
    local reserved = f:last().reservedCommandId
    assert_truthy(reserved and reserved ~= f.writes[#f.writes].id)
    f:grant()
    assert_equal(reserved, f.writes[#f.writes].id)
    assert_equal({ type = "requestCheck", revision = "three", grantId = "grant", intent = selection }, f:last())
    f:signal("challenge", { revision = "three", challengeId = "renew" })
    assert_equal(nil, f:last().reservedCommandId)
    f:grant()
    assert_equal("confirm", f:last().phase)
    f:edit("four")
    f:accept()
    assert_equal("updateAttention", f:last().type)
    f:manual()
    assert_equal("grant", f:last().grantId)
  end)

  it("pauses uncertain editors, releases the socket and wakes only on fresh focus", function()
    local f = fixture(false)
    assert_equal({}, f:sent())
    assert_equal(true, f.connection.closed)
    assert_equal("focus_unverified", f.view.state.reason)
    f:edit("two")
    f:tick()
    assert_equal(1, #f.connections)
    f:focus(true)
    assert_equal("two", f:last().snapshot.revision)
    f:accept()
    f.focused = false
    f:challenge()
    assert_equal("release", f:last().phase)
    assert_equal(true, f.connection.closed)
  end)

  it("backs off when a reconnect drops editor focus and recovers when the capability returns", function()
    for _, lost_run in ipairs({ true, false }) do
      local f = fixture()
      f:offer()
      f:dispatch()
      f.finish_apply(nil, { status = "applied", snapshot = snapshot("two") })
      f.connection.disconnect()
      local delay = vim.tbl_values(f.timers)[1]
      f.capabilities = {}
      f.lost_run = not lost_run
      f:tick()
      assert_equal({}, f.errors)
      assert_equal({}, f:sent())
      assert_equal(true, f.connection.closed)
      local retry = vim.tbl_values(f.timers)[1]
      assert_truthy(retry and retry > delay)

      f:edit("three")
      f.capabilities = { capability }
      f.lost_run = lost_run
      f:tick()
      assert_equal(lost_run and { "openDocument" } or { "completeApply", "replaceDocument" }, f:sent())
      assert_equal("three", f:last().snapshot.revision)
      f:accept()
      f:challenge()
      f:grant("restored")
      f:manual()
      assert_equal("restored", f:last().grantId)
    end
  end)

  it("revalidates after reconnect and never replays a submitted check or an old grant", function()
    local f = fixture()
    f:accept()
    f:manual()
    f:challenge()
    local old = f:last().reservedCommandId
    local old_visit = f.visit
    f.connection.disconnect()
    f:tick()
    assert_equal({ "replaceDocument" }, f:sent())
    f:event({ type = "resyncRequired", reason = "documentNotOpen" })
    assert_equal("openDocument", f:last().type)
    f:accept()
    f:challenge()
    assert_truthy(f.visit ~= old_visit)
    assert_truthy(f:last().reservedCommandId and f:last().reservedCommandId ~= old)
    f:grant()
    assert_equal("requestCheck", f:last().type)
    f:display("old", "grant", f.writes[#f.writes].id)
    assert_equal("checking", f.view.state.type)
    f.connection.disconnect()
    f:tick()
    f:accept()
    f:challenge()
    assert_equal(nil, f:last().reservedCommandId)
    f:grant("next")
    f:display("old", "grant")
    assert_equal("pending", f.view.state.type)
    f:display("new", "next")
    assert_equal("checking", f.view.state.type)
    f:signal("interrupted", { checkId = "new", grantId = "next" })
    f:display("new", "next")
    assert_equal("pending", f.view.state.type)
  end)
end)
