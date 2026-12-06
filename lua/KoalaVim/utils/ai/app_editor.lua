-- `ai.mux.editor` in the Herdr desktop app (herdr-app): the proxy editor runs in a
-- separate Neovim, in a pane split off the agent's, while this Neovim's pane is
-- minimized to a strip (`pane.minimize`). Closing the editor applies the prompt, gives
-- this pane its size back and returns to the agent (see mux_editor.lua for the herdr TUI).
local M = {}

--- `ai.mux.editor_size` as a share of the split pane, 0.05..0.95 (default half).
local function share()
	local mux = require('KoalaVim').conf.ai.mux
	local pct = tonumber(mux and mux.editor_size) or 50
	return math.min(math.max(pct, 5), 95) / 100
end

-- Per proxy FIFO: what to undo when its editor closes.
---@type table<string, {agent:string, minimized:boolean, restore_zoom:boolean, on_close?:fun()}>
local pending = {}

---@param command string
---@param args table
---@return table? reply
local function app(command, args)
	local out = vim.system({ 'herdr-app', 'do', command, vim.json.encode(args) }, { text = true }):wait(3000)
	local ok, reply = pcall(vim.json.decode, out.stdout or '')
	if out.code ~= 0 or not ok or type(reply) ~= 'table' or reply.error then
		return nil, (ok and type(reply) == 'table' and reply.error) or out.stderr
	end
	return reply
end

--- Every terminal the window shows: its pane, tab, and whether it's zoomed/minimized.
---@return table<string, {pane:string, tab:string, zoomed:boolean, minimized:boolean}>
local function terminals()
	local ret = {}
	local out = vim.system({ 'herdr-app', 'ls' }, { text = true }):wait(3000)
	local ok, data = pcall(vim.json.decode, out.stdout or '')
	for _, space in ipairs(ok and type(data) == 'table' and data.spaces or {}) do
		for _, tab in ipairs(space.tabs or {}) do
			for _, t in ipairs(tab.terminals or {}) do
				if t.terminal and t.pane then
					ret[t.terminal] =
						{ pane = t.pane, tab = tab.id, zoomed = t.zoomed == true, minimized = t.minimized == true }
				end
			end
		end
	end
	return ret
end

---@param file string
---@param pipe string
---@param agent string the agent's terminal (herdr-core address)
---@param layout string
---@param on_close? fun() runs on close instead of releasing the proxy (Claude's handoff)
---@return boolean opened
function M.open(file, pipe, agent, layout, on_close)
	local direction = ({ ['pane-right'] = 'right', ['pane-down'] = 'down' })[layout]
	if not direction then
		if layout == 'floating' then
			vim.notify_once('ai.mux.editor "floating" is herdr-only; editing in Neovim instead', vim.log.levels.WARN)
		else
			vim.notify('Invalid ai.mux.editor: ' .. tostring(layout), vim.log.levels.WARN)
		end
		return false
	end
	local root = vim.fs.dirname(
		vim.api.nvim_get_runtime_file('external-configs/herdr-editor/herdr-plugin.toml', false)[1] or ''
	)
	if root == '' or root == '.' then
		vim.notify('KoalaVim herdr-editor files are missing; opening the editor in Neovim', vim.log.levels.WARN)
		return false
	end

	local shown = terminals()
	local agent_pane = shown[agent]
	if not agent_pane then
		return false
	end
	local host = vim.env.HC_TERMINAL_ID
	local host_pane = shown[host]

	-- The child uses the same Neovim and config as this one, with its own server and
	-- no AI launch mode or session saving (external-configs/herdr-editor).
	local config = vim.fn.stdpath('config') .. '/init.lua'
	if vim.fn.filereadable(config) == 0 then
		config = 'NONE'
	end
	local env = {
		KOALA_EDITOR_MODULE = 'KoalaVim.utils.ai.app_editor',
		KOALA_EDITOR_NVIM = vim.v.progpath,
		KOALA_EDITOR_HOST = vim.v.servername,
		KOALA_EDITOR_HOST_TERMINAL = host,
		KOALA_EDITOR_CONFIG = config,
		KOALA_EDITOR_INIT = root .. '/init.lua',
		KOALA_EDITOR_FILE = file,
		KOALA_EDITOR_PIPE = pipe,
		KOALA_EDITOR_AGENT = agent,
		KOALA_EDITOR_RESTORE_ZOOM = agent_pane.zoomed and '1' or '0',
		KOALA_EDITOR_FLOATING = '0',
		KOALA_EDITOR_APP = vim.fn.exepath('herdr-app'),
		PATH = vim.env.PATH or '',
	}
	for _, key in ipairs({
		'NVIM_APPNAME',
		'KOALA_KVIM_CONF',
		'KOALA_ENV_KVIM_CONF',
		'XDG_CONFIG_HOME',
		'XDG_DATA_HOME',
		'XDG_STATE_HOME',
		'XDG_CACHE_HOME',
	}) do
		if vim.env[key] then
			env[key] = vim.env[key]
		end
	end

	-- A split ends its tab's zoom; the agent's comes back when the editor closes.
	local reply, err = app('pane.split', {
		direction = direction,
		pane = agent_pane.pane,
		size = share(),
		argv = { vim.fn.exepath('bash'), root .. '/editor.sh' },
		folder = vim.fn.getcwd(),
		env = env,
		labels = { ['sidekick.editor'] = 'pane' },
	})
	if not reply then
		vim.notify(
			'Could not open the herdr-app editor: ' .. tostring(err) .. '. Opening it in Neovim instead.',
			vim.log.levels.WARN
		)
		return false
	end

	-- This Neovim gives its room to the agent and the editor while the prompt is open.
	local minimized = false
	if host_pane and host_pane.tab == agent_pane.tab and not host_pane.minimized then
		minimized = app('pane.minimize', { pane = host_pane.pane, mode = 'on' }) ~= nil
	end
	pending[pipe] = { agent = agent, minimized = minimized, restore_zoom = agent_pane.zoomed, on_close = on_close }
	return true
end

--- Release the agent, give this Neovim's pane its size back and return focus. The
--- editor's pane closes with its Neovim. Called over RPC by the editor (init.lua or
--- editor.sh), possibly twice.
---@param pipe string
---@return integer
function M.finish(pipe)
	local state = pending[pipe]
	if not state then
		return 1
	end
	pending[pipe] = nil
	local on_close = state.on_close
	if on_close then
		vim.schedule(on_close)
	else
		local quoted_pipe = vim.fn.shellescape(pipe)
		vim.system({ 'sh', '-c', 'if [ -p ' .. quoted_pipe .. ' ]; then printf "done\\n" > ' .. quoted_pipe .. '; fi' })
	end
	vim.schedule(function()
		local host = vim.env.HC_TERMINAL_ID
		if state.minimized then
			app('pane.minimize', { terminal = host, mode = 'off' })
		end
		if not require('KoalaVim.utils.ai.general').focus_after_edit() then
			app('pane.focus', { terminal = host })
			return
		end
		app('pane.focus', { terminal = state.agent })
		if state.restore_zoom then
			local agent_pane = terminals()[state.agent]
			if agent_pane then
				app('pane.zoom', { pane = agent_pane.pane, mode = 'on' })
			end
		end
	end)
	return 1
end

return M
