local Focus = {}
Focus.__index = Focus

function Focus.new(run)
  return setmetatable({ run = run, retired_grants = {}, challenges = {} }, Focus)
end

function Focus:cancel_timeout()
  if self.timeout then
    self.timeout()
    self.timeout = nil
  end
end

function Focus:await_response()
  self:cancel_timeout()
  local run = self.run
  local session = run.session
  local cancel
  cancel = run.delay(10000, function()
    if run.session ~= session or self.timeout ~= cancel then
      return
    end
    self.timeout = nil
    if self.confirmed and not self.grant then
      self:retire_manual()
    end
    run:_disconnected(session)
  end)
  self.timeout = cancel
end

function Focus:retire_manual()
  local run = self.run
  local pending = run.pending_check
  if not pending then
    return
  end
  run.pending_check = nil
  if pending.command_id then
    run.retired_check_command_ids[pending.command_id] = true
  end
  if pending.check_id then
    run.retired_check_ids[pending.check_id] = true
  end
  if pending.reserved and self.visit and run.session then
    run:_send({
      type = "editorFocus",
      phase = "withdraw",
      visitId = self.visit,
      reservedCommandId = pending.reserved,
    })
  end
end

function Focus:current_manual()
  local run = self.run
  local pending = run.pending_check
  if pending and not pending.command_id and pending.is_current and not pending.is_current() then
    self:retire_manual()
    run:_publish_state({ type = "pending" })
    return nil
  end
  return pending
end

function Focus:clear_grant()
  local run = self.run
  if self.grant then
    self.retired_grants[self.grant] = true
  end
  self.grant = nil
  self.confirmed = nil
  run.current_check_id = nil
  run.current_check_lineage_id = nil
  run.resumable_check = nil
  run:_invalidate_actions({ status = "stale" })
end

function Focus:idle()
  local run = self.run
  if not self.paused or run.apply_lease_action_id or next(run.transaction_receipts) or self.releasing then
    return
  end
  local session = run.session
  run.session = nil
  run.document_opened = false
  if session then
    session:close()
  end
end

function Focus:pause(reason)
  if self.paused then
    return
  end
  local run = self.run
  local visit = self.visit
  self.visit = nil
  self.paused = reason or "editor_unfocused"
  self:cancel_timeout()
  self:retire_manual()
  self:clear_grant()
  run:_publish_state({ type = "inactive", reason = self.paused })
  if visit and run.session then
    self.releasing = true
    run:_send({ type = "editorFocus", phase = "release", visitId = visit }, nil, function()
      self.releasing = nil
      self:idle()
    end)
  else
    self:idle()
  end
end

function Focus:verify()
  local run = self.run
  local ok, focused, reason = pcall(run.host.editor_focus, run.host)
  if not ok or focused ~= true then
    self:pause(reason or "focus_unverified")
    return false
  end
  return true
end

function Focus:resume()
  if not self.paused or not self:verify() then
    return
  end
  local run = self.run
  self.paused = nil
  run.last_sent_attention = nil
  run.pending_attention = run.latest_attention
  run:_publish_state({ type = "pending" })
  if not run.session then
    run:_connect()
  elseif not self.waiting and not run.apply_lease_action_id then
    self:sync("replaceDocument")
  end
end

function Focus:sync(kind)
  local run = self.run
  if self.waiting or not run.session or run.apply_lease_action_id then
    return
  end
  if self.paused and not next(run.transaction_receipts) then
    self:idle()
    return
  end
  run.document_opened = false
  local id = run.id_generator()
  self.waiting = { id = id, revision = run.latest_snapshot.revision, kind = kind }
  self:await_response()
  run:_send({ type = kind, snapshot = run.latest_snapshot }, id)
end

function Focus:claim()
  local run = self.run
  if not self.grant and not self:verify() then
    return
  end
  if self.paused or not run.document_opened or not run.session or not run:_flush_attention() then
    return
  end
  if self.grant then
    run:_send_pending_check()
    return
  end
  self.visit = self.visit or run.id_generator()
  self.confirmed = nil
  self:await_response()
  run:_send({ type = "editorFocus", phase = "claim", visitId = self.visit, revision = run.latest_snapshot.revision })
end

function Focus:accepted(event, cause)
  local waiting = self.waiting
  if not waiting or (cause and cause ~= waiting.id) then
    return
  end
  if event.type == "resyncRequired" then
    if waiting.kind == "replaceDocument" then
      self.waiting = nil
      self:sync("openDocument")
    end
    return
  end
  if event.revision ~= waiting.revision then
    return
  end
  self:cancel_timeout()
  self.waiting = nil
  local run = self.run
  if self.paused then
    self:idle()
  elseif event.revision ~= run.latest_snapshot.revision then
    self:sync("replaceDocument")
  else
    run.document_opened = true
    self:claim()
  end
end

function Focus:interrupt(event)
  local run = self.run
  local pending = run.pending_check
  local matched = pending
    and (
      (event.requestId and (event.requestId == pending.command_id or event.requestId == pending.reserved))
      or (event.checkId and event.checkId == pending.check_id)
    )
  if matched then
    pending.reserved = nil
    self:retire_manual()
  end
  if event.checkId then
    run.retired_check_ids[event.checkId] = true
  end
  if
    (event.checkId and event.checkId == run.current_check_id) or (matched and pending.check_id == run.current_check_id)
  then
    run.current_check_id = nil
    run:_invalidate_actions({ status = "stale" })
    run:_publish_state({ type = "pending" })
  end
end

function Focus:event(event)
  if event.visitId ~= self.visit or (event.grantId and self.retired_grants[event.grantId]) then
    return
  end
  local run = self.run
  if event.phase == "interrupted" or event.phase == "revoked" then
    if event.grantId and event.grantId ~= self.grant then
      return
    end
    if event.phase == "interrupted" then
      self:interrupt(event)
    else
      self:retire_manual()
      self:clear_grant()
      run:_publish_state({ type = "pending" })
      self:await_response()
    end
    return
  end
  if not run.document_opened or event.revision ~= run.latest_snapshot.revision or not self:verify() then
    return
  end
  if not run.document_opened or event.revision ~= run.latest_snapshot.revision then
    return
  end
  if event.phase == "challenge" then
    if self.challenges[event.challengeId] then
      return
    end
    self.challenges[event.challengeId] = true
    local pending = self:current_manual()
    if pending and not pending.command_id and not self.grant then
      pending.reserved = run.id_generator()
    end
    self.confirmed = event.revision
    self:await_response()
    run:_send({
      type = "editorFocus",
      phase = "confirm",
      visitId = self.visit,
      revision = event.revision,
      challengeId = event.challengeId,
      reservedCommandId = pending and pending.reserved,
    })
  elseif event.phase == "granted" and self.confirmed == event.revision then
    if self.grant and self.grant ~= event.grantId then
      return
    end
    run.retry_delay = nil
    self.confirmed = nil
    self:cancel_timeout()
    if not self.grant then
      run:_publish_state({ type = "pending" })
    end
    self.grant = event.grantId
    run:_send_pending_check()
  end
end

return Focus
