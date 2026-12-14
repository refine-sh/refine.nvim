local root = vim.fn.getcwd()
package.path = table.concat({ root .. "/lua/?.lua", root .. "/lua/?/init.lua", package.path }, ";")
local wire = require("refine.transport.wire")
local cases = vim.json.decode(table.concat(vim.fn.readfile(arg[1]), "\n")).cases
for _, case in ipairs(cases) do
  local capabilities = case.activated and { wire.EDITOR_FOCUS_CAPABILITY } or {}
  local message = case.message
  local ok, result
  if message.command then
    ok, result = pcall(wire.validate_command, message.command, capabilities, message.id)
  else
    ok, result = pcall(wire.decode_event, message, capabilities)
  end
  assert(ok == case.valid, case.id .. ": " .. tostring(result))
  if ok and message.event then
    assert(vim.deep_equal(result, message), case.id)
  end
end
print("PASS editor focus vectors")
