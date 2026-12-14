local M = {}

local environment_frontends = {
  ["Apple_Terminal"] = "terminal",
  ["iTerm.app"] = "iterm2",
  ["ghostty"] = "ghostty",
  ["WezTerm"] = "wezterm",
  ["kitty"] = "kitty",
  ["Alacritty"] = "alacritty",
}

local function detected_id()
  if vim.env.SSH_CONNECTION or vim.env.SSH_TTY then
    return nil
  end
  if vim.g.neovide then
    return "neovide"
  end
  if vim.env.KITTY_WINDOW_ID then
    return "kitty"
  elseif vim.env.ALACRITTY_WINDOW_ID then
    return "alacritty"
  elseif vim.env.WEZTERM_PANE then
    return "wezterm"
  elseif vim.env.GHOSTTY_RESOURCES_DIR then
    return "ghostty"
  end
  return environment_frontends[vim.env.TERM_PROGRAM]
end

function M.detect(configured)
  if configured ~= "auto" then
    return { id = configured }
  end
  local uis = vim.api.nvim_list_uis()
  if #uis ~= 1 then
    return nil
  end
  local id = detected_id()
  return id and { id = id } or nil
end

local function query(args)
  local result = vim.system(args, { stderr = false }):wait(150)
  if result.code == 0 and result.stdout then
    return vim.trim(result.stdout)
  end
end

local function kitty_focused(pid)
  local socket = vim.env.KITTY_LISTEN_ON
  local id = vim.env.KITTY_WINDOW_ID
  if not socket or not socket:match("^unix:/") or not id or not id:match("^%d+$") then
    return false
  end
  local reply = query({
    "kitten",
    "@",
    "--to",
    socket,
    "--use-password",
    "never",
    "ls",
    "--match",
    "id:" .. id,
  })
  if not reply then
    return false
  end
  local windows = vim.json.decode(reply)
  local window = #windows == 1 and windows[1]
  local tab = window and window.is_focused == true and #window.tabs == 1 and window.tabs[1]
  local pane = tab and tab.is_focused == true and #tab.windows == 1 and tab.windows[1]
  if not pane or pane.is_focused ~= true or tostring(pane.id) ~= id then
    return false
  end
  for _, process in ipairs(pane.foreground_processes) do
    if process.pid == pid then
      return true
    end
  end
  return false
end

local tmux_fields = {
  "client_flags",
  "client_termfeatures",
  "focus-events",
  "pane_id",
  "window_active",
  "pane_active",
  "pane_in_mode",
  "pane_tty",
  "client_control_mode",
  "client_prefix",
  "client_key_table",
  "client_termname",
  "session_attached",
  "client_readonly",
}
local tmux_format = "#{" .. table.concat(tmux_fields, "}|#{") .. "}"

local terminals = {
  ["xterm-kitty"] = "kitty",
  ["xterm-ghostty"] = "ghostty",
  ["wezterm"] = "wezterm",
  ["alacritty"] = "alacritty",
}

local function tmux_focused(id, pid)
  local pane = vim.env.TMUX_PANE
  if not pane or not pane:match("^%%%d+$") then
    return false
  end
  local reply = query({ "tmux", "list-clients", "-t", pane, "-F", tmux_format })
  if not reply or reply:find("\n") then
    return false
  end
  local values = vim.split(reply, "|", { plain = true })
  if #values ~= #tmux_fields then
    return false
  end
  local client = {}
  for i, field in ipairs(tmux_fields) do
    client[field] = values[i]
  end
  local flags = vim.split(client.client_flags, ",")
  if
    not vim.tbl_contains(flags, "attached")
    or not vim.tbl_contains(flags, "focused")
    or not vim.tbl_contains(vim.split(client.client_termfeatures, ","), "focus")
    or client["focus-events"] ~= "1"
    or client.pane_id ~= pane
    or client.window_active ~= "1"
    or client.pane_active ~= "1"
    or client.pane_in_mode ~= "0"
    or client.client_control_mode ~= "0"
    or client.client_prefix ~= "0"
    or client.client_key_table ~= "root"
    or terminals[client.client_termname] ~= id
    or client.session_attached ~= "1"
    or client.client_readonly ~= "0"
  then
    return false
  end
  local process = query({ "/bin/ps", "-p", tostring(pid), "-o", "pgid=,tpgid=,tty=" })
  local group, foreground, tty = (process or ""):match("^(%d+)%s+(%d+)%s+(tty%w+)$")
  return tty ~= nil and group == foreground and client.pane_tty == "/dev/" .. tty
end

local function focused(frontend)
  local uis = vim.api.nvim_list_uis()
  if #uis ~= 1 or not frontend or frontend.id ~= detected_id() or vim.env.STY or vim.env.ZELLIJ then
    return false
  end
  local ui = uis[1]
  local channel = vim.api.nvim_get_chan_info(ui.chan)
  if not ui.stdin_tty or not ui.stdout_tty or channel.stream ~= "stdio" or channel.client.name ~= "nvim-tui" then
    return false
  end
  local pid = channel.client.attributes.pid
  if type(pid) ~= "number" or pid <= 0 then
    return false
  end
  if vim.env.TMUX then
    return tmux_focused(frontend.id, pid)
  end
  return frontend.id == "kitty" and kitty_focused(pid)
end

function M.focused(frontend)
  local ok, verified = pcall(focused, frontend)
  return ok and verified == true
end

return M
