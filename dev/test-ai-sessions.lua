-- Run from the repository root with: nvim --headless -u NONE -l dev/test-ai-sessions.lua
-- Uses the sidekick.nvim checkout next to this one.
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.opt.rtp:prepend(vim.fn.fnamemodify(vim.fn.getcwd(), ':h') .. '/sidekick.nvim')
vim.env.HC_TERMINAL_ID = 'nvim'

local executable = vim.fn.executable
vim.fn.executable = function(name)
	if name == 'herdr-app' or name == 'hc' or name == 'cswap' or name == 'claude' then
		return 1
	end
	return name == 'codex' and 0 or executable(name)
end

package.loaded['KoalaVim'] = { conf = { ai = { cswap = { account = 'a@x.com' } } } }

local app = {
	spaces = {
		{
			name = 'skipped',
			tabs = { { name = 'misc', terminals = { { terminal = 't9', status = 'idle', app = 'claude-code' } } } },
		},
		{
			name = 'koala',
			tabs = {
				{
					name = 'editor',
					terminals = {
						{ terminal = 'nvim', status = 'idle', app = 'claude-code', number = 1 }, -- this Neovim: never listed
						{ terminal = 't2', status = 'working', app = 'claude-code', number = 2, name = 'fix lock' },
						{ terminal = 'shell', status = vim.NIL, app = vim.NIL }, -- not an agent
					},
				},
			},
		},
		{
			name = 'herdr',
			tabs = {
				{ name = 'review', terminals = { { terminal = 't1', status = 'blocked', app = 'codex', number = 1 } } },
			},
		},
	},
}
local accounts = {
	activeAccountNumber = 2,
	accounts = {
		{ number = 1, email = 'a@x.com', usageStatus = 'relogin_required' },
		{
			number = 2,
			email = 'b@x.com',
			usageStatus = 'ok',
			usage = { fiveHour = { pct = 40 }, sevenDay = { pct = 12 } },
		},
	},
}
local outputs = {
	['herdr-app ls'] = app,
	['hc ls --json'] = { terminals = { { address = 't2', cwd = '/repo' } } },
	['hc ls --json --label sidekick.editor=proxy'] = { terminals = { { address = 't2' } } },
	['hc ls --json --label sidekick.host=nvim'] = { terminals = {} },
	['cswap list --json'] = accounts,
	['hc get t1 --json'] = { address = 't1', state = 'live' },
	['hc get t2 --json'] = { address = 't2', state = 'live' },
}
local calls = {}
vim.system = function(cmd, _, cb)
	local key = table.concat(cmd, ' ')
	calls[#calls + 1] = key
	local out = outputs[key]
	local r = { code = out and 0 or 1, stdout = out and vim.json.encode(out) or '' }
	if cb then
		cb(r)
	end
	return {
		wait = function()
			return r
		end,
	}
end

require('sidekick').setup({ cli = { tools = { cswap = require('KoalaVim.utils.ai.claude').cswap_tool() } } })
local sessions = require('KoalaVim.utils.ai.sessions')
sessions.setup()

-- Agents follow the sidebar's numbers, then the unnumbered ones; this Neovim and plain
-- shells aren't listed.
local results = {
	app = vim.json.decode(vim.json.encode(app), { luanil = { object = true, array = true } }),
	hc = outputs['hc ls --json'],
	proxy = outputs['hc ls --json --label sidekick.editor=proxy'],
	mine = outputs['hc ls --json --label sidekick.host=nvim'],
	accounts = accounts,
}
local agents = sessions.agents(results)
assert(#agents == 3, vim.inspect(agents))
assert(agents[1].address == 't1' and agents[1].number == 1 and agents[1].space == 'herdr', vim.inspect(agents[1]))
assert(agents[2].address == 't2' and agents[2].title == 'fix lock' and agents[2].cwd == '/repo' and agents[2].proxy)
assert(agents[3].address == 't9' and agents[3].number == nil and agents[3].title == 'misc' and not agents[3].proxy)

-- Account rows come first (the configured one is the default), then other installed tools
-- (cswap has its account rows), then agents.
local items = sessions.items(results)
assert(items[1].kind == 'account' and items[1].default and items[1].usage == 're-login needed', vim.inspect(items[1]))
assert(items[2].kind == 'account' and not items[2].default and items[2].usage == '5h 40%  7d 12%', items[2].usage)
local kinds = {}
for _, item in ipairs(items) do
	kinds[#kinds + 1] = item.kind == 'tool' and item.tool or item.kind
	assert(#sessions.format(item) > 0)
end
assert(not vim.tbl_contains(kinds, 'cswap') and not vim.tbl_contains(kinds, 'codex'), vim.inspect(kinds))
assert(vim.tbl_contains(kinds, 'claude'), vim.inspect(kinds))
assert(kinds[#kinds] == 'agent' and kinds[#kinds - 2] == 'agent', vim.inspect(kinds))

-- Choosing an account makes it the default for new cswap sessions.
local claude = require('KoalaVim.utils.ai.claude')
claude.set_cswap_account('b@x.com')
assert(claude.cswap_account() == 'b@x.com')
local cmd = require('sidekick.config').get_tool('cswap').cmd
assert(table.concat(cmd, ' ') == 'cswap run b@x.com --', table.concat(cmd, ' '))
assert(sessions.items(results)[2].default)

-- Attaching to an agent makes it sidekick's target (no terminal), moves its host here and
-- shows it in the statusline.
calls = {}
sessions.attach_agent(agents[2])
local Session = require('sidekick.cli.session')
local s = Session._attached['herdr-app:t2']
assert(
	s and s.backend == 'herdr_app' and s.hc_terminal == 't2' and s.tool.name == 'claude',
	vim.inspect(Session._attached)
)
assert(vim.tbl_count(Session._attached) == 1, vim.inspect(vim.tbl_keys(Session._attached)))
assert(vim.tbl_contains(calls, 'hc label t2 sidekick.host=nvim'), vim.inspect(calls))
assert(
	vim.wait(500, function()
		return sessions.status == '󰚩 2 fix lock'
	end, 10),
	tostring(sessions.status)
)
assert(sessions.agents(results)[2].attached)

-- Attaching to another agent swaps the target.
sessions.attach_agent(agents[1])
assert(
	Session._attached['herdr-app:t2'] == nil and Session._attached['herdr-app:t1'],
	vim.inspect(vim.tbl_keys(Session._attached))
)
assert(Session._attached['herdr-app:t1'].tool.name == 'codex')
assert(
	vim.wait(500, function()
		return sessions.status == '󰚩 1 review'
	end, 10),
	tostring(sessions.status)
)

-- Detaching clears the statusline.
Session.detach(Session._attached['herdr-app:t1'])
assert(
	vim.wait(500, function()
		return sessions.status == nil
	end, 10),
	tostring(sessions.status)
)

print('ok')
