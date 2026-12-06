-- The window host Neovim and its agents run in: the herdr TUI or the Herdr desktop app.
--
-- herdr: panes are addressed by `HERDR_PANE_ID` and driven with the `herdr` CLI and socket.
-- herdr-app: terminals are addressed by `HC_TERMINAL_ID` (herdr-core addresses such as `t7`)
-- and driven with `herdr-app do`. Zoom is per window there and only the app knows it, so
-- the nvim-aware mod handles it (`editor_enter` / `editor_leave`).
local M = {}

-- The mod that handles zoom and focus around prompt edits in herdr-app
local APP_MOD = 'nvim-aware'

---@param v? string
local function set(v)
	return v ~= nil and v ~= '' and v or nil
end

---@return 'herdr'|'herdr_app'|nil
function M.kind()
	if set(vim.env.HERDR_PANE_ID) then
		return 'herdr'
	end
	if set(vim.env.HC_TERMINAL_ID) then
		return 'herdr_app'
	end
end

--- This Neovim's pane (herdr) or terminal (herdr-app).
---@return string?
function M.self_id()
	return set(vim.env.HERDR_PANE_ID) or set(vim.env.HC_TERMINAL_ID)
end

--- The agent an `$EDITOR` call came from, when it runs outside this Neovim.
--- A tool in a Neovim terminal inherits Neovim's id, so it reads as Neovim's own.
---@param caller? string
---@return string?
function M.agent_of(caller)
	caller = set(caller)
	if caller and caller ~= M.self_id() then
		return caller
	end
end

--- The session runs in a pane of its own (herdr or herdr-app), not in a Neovim terminal.
---@param session sidekick.cli.Session
---@return 'herdr'|'herdr_app'|nil
function M.native_kind(session)
	if session.backend == 'herdr' and not session.herdr_embedded then
		return 'herdr'
	end
	if session.backend == 'herdr_app' and session.hc_terminal then
		return 'herdr_app'
	end
end

--- The pane/terminal a sidekick session runs in, when it runs outside Neovim.
---@param session sidekick.cli.Session
---@return string? id, 'herdr'|'herdr_app'|nil kind
function M.native_id(session)
	local kind = M.native_kind(session)
	if kind == 'herdr' then
		return session.herdr_pane_id, kind
	elseif kind == 'herdr_app' then
		return session.hc_terminal, kind
	end
end

--- Sidekick started the session from this Neovim.
---@param session sidekick.cli.Session
function M.owned(session)
	if session.backend == 'herdr' then
		return session.herdr_token ~= nil
	end
	return session.herdr_app_owned == true
end

---@param command string
---@param args? table|string `string`: a mod command suffix, `command:args`
---@param on_fail? fun()
local function app_do(command, args, on_fail)
	local cmd = { 'herdr-app', 'do', command }
	if type(args) == 'table' then
		cmd[#cmd + 1] = vim.json.encode(args)
	end
	vim.system(cmd, { text = true }, function(out)
		if out.code ~= 0 and on_fail then
			vim.schedule(on_fail)
		end
	end)
end

--- Close the herdr-app panes of the agents this Neovim started (a restart starts them
--- again, `--continue`d). Detaching leaves a herdr-app agent running, and agents only
--- attached to (`<leader>as`) stay. Waits, as Neovim is about to quit.
function M.close_owned_agents()
	if M.kind() ~= 'herdr_app' then
		return
	end
	local ok, State = pcall(require, 'sidekick.cli.state')
	if not ok then
		return
	end
	local app = require('sidekick.cli.session.herdr_app')
	for _, state in ipairs(State.get({ attached = true })) do
		local id, kind = M.native_id(state.session)
		local pane = kind == 'herdr_app' and M.owned(state.session) and app.pane_of(id)
		if pane then
			app.app('pane.close', { pane = pane })
		end
	end
end

--- Focus a herdr pane via herdr's control socket.
---@param pane_id string
local function herdr_focus(pane_id)
	local socket = vim.env.HERDR_SOCKET_PATH
	if not socket or socket == '' then
		return
	end
	local pipe = vim.uv.new_pipe(false)
	if not pipe then
		return
	end
	pipe:connect(socket, function(err)
		if err then
			return pipe:close()
		end
		local req = { id = 'koala.editor', method = 'pane.focus', params = { pane_id = pane_id } }
		pipe:write(vim.json.encode(req) .. '\n', function()
			pipe:close()
		end)
	end)
end

--- Focus a pane (herdr) or the pane showing a terminal (herdr-app). No-op outside both.
---@param id? string
function M.focus(id)
	id = set(id)
	if not id then
		return
	end
	local kind = M.kind()
	if kind == 'herdr' then
		herdr_focus(id)
	elseif kind == 'herdr_app' then
		app_do('pane.focus', { terminal = id })
	end
end

--- Press Ctrl-G in an agent's pane/terminal, so it opens `$EDITOR`.
---@param id string
---@param kind? 'herdr'|'herdr_app' defaults to the host Neovim runs in
---@return boolean sent
function M.send_ctrl_g(id, kind)
	kind = kind or M.kind()
	if kind == 'herdr' then
		return (pcall(vim.system, { 'herdr', 'pane', 'send-keys', id, 'ctrl+g' }))
	elseif kind == 'herdr_app' then
		return (
			pcall(app_do, 'terminal.send_key', { terminal = id, keys = 'ctrl-g' }, function()
				-- not shown in the window: the core presses it after a quiet moment
				vim.system({ 'hc', 'keys', id, 'ctrl+g' })
			end)
		)
	end
	return false
end

--- Move focus from the agent to Neovim before editing. Hosts keep a tab zoomed when focus
--- moves between panes, so an agent's zoom is taken off first (and restored on leave);
--- otherwise Neovim would inherit it.
---@param agent? string
---@return boolean restore_zoom
function M.enter_editor(agent)
	if not agent then
		return false
	end
	local kind = M.kind()
	if kind == 'herdr' then
		local util = require('sidekick.util')
		local restore_zoom = false
		local _, raw = util.exec({ 'herdr', 'pane', 'layout', '--pane', agent }, { notify = false })
		local ok, data = pcall(vim.json.decode, raw or '')
		local result = ok and type(data) == 'table' and data.result
		local layout = type(result) == 'table' and result.layout
		if type(layout) == 'table' and layout.zoomed then
			restore_zoom = util.exec({ 'herdr', 'pane', 'zoom', agent, '--off' }, { notify = false }) ~= nil
		end
		M.focus(vim.env.HERDR_PANE_ID)
		return restore_zoom
	elseif kind == 'herdr_app' then
		local self_id = M.self_id()
		-- the mod remembers the zoom it took off; without the mod, just focus
		app_do(('%s.editor_enter:%s:%s'):format(APP_MOD, agent, self_id), nil, function()
			M.focus(self_id)
		end)
	end
	return false
end

--- Hand focus back to the agent, restoring the zoom `enter_editor` took off.
---@param agent string
---@param restore_zoom boolean
function M.leave_editor(agent, restore_zoom)
	local kind = M.kind()
	if kind == 'herdr' then
		if restore_zoom then
			-- Zooming the explicit pane also focuses it.
			require('sidekick.util').exec({ 'herdr', 'pane', 'zoom', agent, '--on' }, { notify = false })
		else
			M.focus(agent)
		end
	elseif kind == 'herdr_app' then
		app_do(('%s.editor_leave:%s:%s'):format(APP_MOD, agent, M.self_id()), nil, function()
			M.focus(agent)
		end)
	end
end

return M
