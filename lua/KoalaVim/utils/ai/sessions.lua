-- <leader>as: one picker to start a session (as a cswap account, or with another tool) or
-- to attach to any agent running in the Herdr desktop app, listed in the sidebar's order
-- with its number and tab title. The attached session is the target of sends and is
-- shown in the statusline.
local M = {}

local claude = require('KoalaVim.utils.ai.claude')
local general = require('KoalaVim.utils.ai.general')

local APP_ID = 'herdr-app:'

---@param cmd string[]
---@param cb fun(data: table?)
local function json_async(cmd, cb)
	local ok = pcall(vim.system, cmd, { text = true }, function(r)
		local data
		if r.code == 0 then
			local decoded, value = pcall(vim.json.decode, r.stdout or '', { luanil = { object = true, array = true } })
			data = decoded and type(value) == 'table' and value or nil
		end
		vim.schedule(function()
			cb(data)
		end)
	end)
	if not ok then
		vim.schedule(function()
			cb(nil)
		end)
	end
end

--- Run every command in `cmds` (name -> argv) at once; `cb` gets name -> decoded JSON.
---@param cmds table<string, string[]>
---@param cb fun(results: table<string, table?>)
local function gather(cmds, cb)
	local results, pending = {}, vim.tbl_count(cmds)
	if pending == 0 then
		return cb(results)
	end
	for name, cmd in pairs(cmds) do
		json_async(cmd, function(data)
			results[name] = data
			pending = pending - 1
			if pending == 0 then
				cb(results)
			end
		end)
	end
end

local function in_app()
	return vim.env.HC_TERMINAL_ID ~= nil and vim.env.HC_TERMINAL_ID ~= '' and vim.fn.executable('herdr-app') == 1
end

---@class KoalaVim.ai.Agent
---@field address string herdr-core terminal
---@field number? integer the sidebar's number for it
---@field status? string idle/working/blocked/done
---@field kind? string herdr-core's agent kind (claude-code, codex, ...)
---@field title string its tab's title (or its terminal's name)
---@field space string
---@field cwd? string
---@field proxy boolean started by sidekick with the editor proxy: Ctrl-e edits here
---@field host? string the Neovim terminal it reports to (sidekick.host)
---@field attached boolean

--- Agents in herdr-app: the sidebar's numbered ones in its order, then the rest (a skipped
--- space's) as the app lists them.
---@param results table<string, table?>
---@return KoalaVim.ai.Agent[]
function M.agents(results)
	local app, hc = results.app or {}, results.hc or {}
	local cwd, proxy, host = {}, {}, {}
	for _, t in ipairs(hc.terminals or {}) do
		cwd[t.address] = t.cwd
	end
	for _, t in ipairs(results.proxy and results.proxy.terminals or {}) do
		proxy[t.address] = true
	end
	for _, t in ipairs(results.mine and results.mine.terminals or {}) do
		host[t.address] = vim.env.HC_TERMINAL_ID
	end
	local attached = package.loaded['sidekick.cli.session'] and require('sidekick.cli.session')._attached or {}

	local ret = {} ---@type KoalaVim.ai.Agent[]
	for _, space in ipairs(app.spaces or {}) do
		for _, tab in ipairs(space.tabs or {}) do
			for _, t in ipairs(tab.terminals or {}) do
				if t.status and t.terminal ~= vim.env.HC_TERMINAL_ID then
					ret[#ret + 1] = {
						address = t.terminal,
						number = t.number,
						status = t.status,
						kind = t.app,
						title = (t.name and t.name ~= '' and t.name) or tab.name or '',
						space = space.name or '',
						cwd = cwd[t.terminal],
						proxy = proxy[t.terminal] or false,
						host = host[t.terminal],
						attached = attached[APP_ID .. t.terminal] ~= nil,
						order = #ret,
					}
				end
			end
		end
	end
	table.sort(ret, function(a, b)
		if (a.number ~= nil) ~= (b.number ~= nil) then
			return a.number ~= nil
		end
		if a.number and a.number ~= b.number then
			return a.number < b.number
		end
		return a.order < b.order
	end)
	return ret
end

local function is_default_account(account)
	local chosen = claude.cswap_account()
	return chosen ~= nil and (chosen == account.email or chosen == tostring(account.number))
end

---@param account table an entry of `cswap list --json`
local function usage_text(account)
	if account.usageStatus == 'relogin_required' then
		return 're-login needed', 'DiagnosticWarn'
	end
	local u = account.usage
	if not u then
		return account.usageStatus or '', 'Comment'
	end
	local parts = {}
	if u.fiveHour then
		parts[#parts + 1] = ('5h %d%%'):format(u.fiveHour.pct or 0)
	end
	if u.sevenDay then
		parts[#parts + 1] = ('7d %d%%'):format(u.sevenDay.pct or 0)
	end
	return table.concat(parts, '  '), 'Comment'
end

-- stylua: ignore
local status_hl = {
	working = 'DiagnosticInfo',
	blocked = 'DiagnosticWarn',
	done    = 'DiagnosticOk',
	idle    = 'Comment',
}

--- Picker items: new-session rows (cswap accounts, then other installed tools), then agents.
---@param results table<string, table?>
function M.items(results)
	local items = {}
	local tools = require('sidekick.config').tools()

	for _, account in ipairs(results.accounts and results.accounts.accounts or {}) do
		local org = account.organizationName
				and not account.organizationName:find(account.email, 1, true)
				and (' (' .. account.organizationName .. ')')
			or ''
		local usage, usage_hl = usage_text(account)
		items[#items + 1] = {
			kind = 'account',
			account = account,
			text = ('new claude cswap %d %s%s %s'):format(account.number, account.email, org, usage),
			label = ('%d %s%s'):format(account.number, account.email, org),
			usage = usage,
			usage_hl = usage_hl,
			default = is_default_account(account),
		}
	end

	local names = vim.tbl_keys(tools)
	table.sort(names)
	for _, name in ipairs(names) do
		local tool = tools[name]
		local exe = tool.cmd and tool.cmd[1]
		local skip = name == 'cswap' and results.accounts ~= nil
		if not skip and exe and vim.fn.executable(exe) == 1 then
			items[#items + 1] = { kind = 'tool', tool = name, text = 'new ' .. name }
		end
	end

	if results.app then
		for _, agent in ipairs(M.agents(results)) do
			items[#items + 1] = {
				kind = 'agent',
				agent = agent,
				text = ('%s %s %s %s %s'):format(
					agent.number or '',
					agent.space,
					agent.title,
					agent.status or '',
					agent.kind or ''
				),
			}
		end
	else
		-- outside herdr-app: whatever sidekick knows about
		for _, state in ipairs(require('sidekick.cli.state').get({ started = true })) do
			items[#items + 1] = {
				kind = 'state',
				state = state,
				text = ('%s %s'):format(state.tool.name, state.session and state.session.cwd or ''),
			}
		end
	end
	return items
end

---@param item table
---@return snacks.picker.Highlight[]
function M.format(item)
	local ret = {}
	local function add(text, hl)
		ret[#ret + 1] = { text, hl }
	end
	if item.kind == 'account' then
		add('New  ', 'Special')
		add('claude · ', 'Normal')
		add(item.label, 'Normal')
		add('  ' .. item.usage, item.usage_hl)
		if item.default then
			add('  default', 'DiagnosticHint')
		end
	elseif item.kind == 'tool' then
		add('New  ', 'Special')
		add(item.tool, 'Normal')
	elseif item.kind == 'agent' then
		local a = item.agent
		add(('%3s  '):format(a.number or ''), 'Number')
		add(('%-18s '):format(vim.fn.strcharpart(a.space, 0, 18)), 'Directory')
		add('● ', status_hl[a.status] or 'Comment')
		add(('%-8s '):format(a.status or ''), status_hl[a.status] or 'Comment')
		add(a.title, 'Normal')
		if a.kind and a.kind ~= 'claude-code' then
			add('  ' .. a.kind, 'Comment')
		end
		if a.attached then
			add('  attached', 'DiagnosticOk')
		elseif a.host then
			add('  here', 'DiagnosticHint')
		end
		if not a.proxy then
			-- started outside sidekick: its $EDITOR opens in its own pane, not here
			add('  own editor', 'Comment')
		end
	else
		add(item.state.tool.name, 'Normal')
		add('  ' .. (item.state.session and item.state.session.cwd or ''), 'Comment')
		if item.state.attached then
			add('  attached', 'DiagnosticOk')
		end
	end
	return ret
end

local function sidekick()
	local Session = require('sidekick.cli.session')
	Session.setup()
	return Session, require('sidekick.cli.state')
end

--- Detach every attached pane session except `keep`: one target at a time. Sessions in a
--- Neovim terminal stay (detaching them closes their terminal).
---@param keep? string session id
local function detach_others(keep)
	local Session = sidekick()
	for id, s in pairs(Session._attached) do
		if id ~= keep and s.backend ~= 'terminal' then
			Session.detach(s)
		end
	end
end

---@param agent KoalaVim.ai.Agent
function M.attach_agent(agent)
	local Session, State = sidekick()
	local tool = require('sidekick.cli.session.herdr_app').tool_of(agent.kind)
	if not tool then
		vim.notify(('No sidekick tool for agent kind `%s`'):format(agent.kind or '?'), vim.log.levels.WARN)
		return
	end
	if not Session.backends.herdr_app then
		Session.register('herdr_app', require('sidekick.cli.session.herdr_app'))
	end
	local id = APP_ID .. agent.address
	detach_others(id)
	local session = Session._attached[id]
		or Session.new({
			backend = 'herdr_app',
			tool = tool,
			id = id,
			hc_terminal = agent.address,
			mux_session = id,
			cwd = agent.cwd,
			started = true,
		})
	State.attach(State.get_state(session), { show = false })
	M.refresh()
end

---@param tool string
---@param account? table cswap account
function M.start(tool, account)
	if account then
		claude.set_cswap_account(account.email)
	end
	general.set_default_tool(tool)
	detach_others()
	local _, State = sidekick()
	State.attach({ tool = require('sidekick.config').get_tool(tool), installed = true }, { show = true })
	M.refresh()
end

function M.confirm(item)
	if item.kind == 'account' then
		if item.account.usageStatus == 'relogin_required' then
			vim.notify(
				('cswap account %s needs a re-login: log in with Claude Code, then run `cswap add`'):format(
					item.account.email
				),
				vim.log.levels.WARN
			)
		end
		M.start('cswap', item.account)
	elseif item.kind == 'tool' then
		M.start(item.tool)
	elseif item.kind == 'agent' then
		M.attach_agent(item.agent)
	else
		detach_others(item.state.session and item.state.session.id)
		require('sidekick.cli.state').attach(item.state, { show = true })
		M.refresh()
	end
end

local function commands()
	local cmds = {}
	if in_app() then
		cmds.app = { 'herdr-app', 'ls' }
		cmds.hc = { 'hc', 'ls', '--json' }
		cmds.proxy = { 'hc', 'ls', '--json', '--label', 'sidekick.editor=proxy' }
		cmds.mine = { 'hc', 'ls', '--json', '--label', 'sidekick.host=' .. vim.env.HC_TERMINAL_ID }
	end
	return cmds
end

function M.pick()
	local cmds = commands()
	if require('sidekick.config').cli.tools.cswap and vim.fn.executable('cswap') == 1 then
		cmds.accounts = { 'cswap', 'list', '--json' }
	end
	gather(cmds, function(results)
		local items = M.items(results)
		if #items == 0 then
			vim.notify('No AI tools or sessions', vim.log.levels.WARN)
			return
		end
		require('snacks').picker.pick({
			title = 'AI sessions',
			items = items,
			format = M.format,
			preview = 'none',
			layout = { preset = 'select' },
			-- keep the sidebar's order until a query ranks the rows
			matcher = { sort_empty = false },
			sort = { fields = { 'score:desc', 'idx' } },
			confirm = function(picker, item)
				picker:close()
				if item then
					M.confirm(item)
				end
			end,
		})
	end)
end

-- Statusline -----------------------------------------------------------------

M.status = nil ---@type string?
local timer = nil ---@type uv.uv_timer_t?

local function attached_session()
	if not package.loaded['sidekick.cli.session'] then
		return nil
	end
	local _, s = next(require('sidekick.cli.session')._attached)
	return s
end

local function set_status(text)
	if text ~= M.status then
		M.status = text
		vim.cmd.redrawstatus({ bang = true })
	end
end

--- Recompute the statusline text for the attached session (its number and title in
--- herdr-app), and keep it fresh while one is attached.
function M.refresh()
	local s = attached_session()
	if not s then
		set_status(nil)
		if timer then
			timer:stop()
			timer:close()
			timer = nil
		end
		return
	end
	if not timer then
		timer = vim.uv.new_timer()
		timer:start(5000, 5000, vim.schedule_wrap(M.refresh))
	end
	local name = s.tool and s.tool.name or '?'
	if s.backend ~= 'herdr_app' or not s.hc_terminal or not in_app() then
		set_status('󰚩 ' .. name)
		return
	end
	local address = s.hc_terminal
	gather({ app = { 'herdr-app', 'ls' } }, function(results)
		if attached_session() ~= s then
			return
		end
		for _, a in ipairs(M.agents(results)) do
			if a.address == address then
				local title = vim.fn.strcharpart(a.title, 0, 30)
				set_status(('󰚩 %s%s'):format(a.number and (a.number .. ' ') or '', title ~= '' and title or name))
				return
			end
		end
		set_status('󰚩 ' .. name)
	end)
end

function M.setup()
	local group = vim.api.nvim_create_augroup('KoalaAiSessionStatus', { clear = true })
	vim.api.nvim_create_autocmd('User', {
		group = group,
		pattern = { 'SidekickCliAttach', 'SidekickCliDetach' },
		callback = function()
			vim.schedule(M.refresh)
		end,
	})
	vim.api.nvim_create_autocmd('User', {
		group = group,
		pattern = 'SidekickCliAttach',
		callback = function()
			require('KoalaVim.utils.ai.host').watch_external()
		end,
	})
	vim.api.nvim_create_autocmd('User', {
		group = group,
		pattern = 'SidekickCliDetach',
		callback = function(ev)
			require('KoalaVim.utils.ai.host').on_detach(ev.data and ev.data.id)
		end,
	})
	-- Edit agent prompts through agents-bridge when it is running
	pcall(function()
		require('KoalaVim.utils.ai.bridge_editor').setup()
	end)
end

return M
