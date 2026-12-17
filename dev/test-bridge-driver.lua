-- KoalaVim as the client driver for the agents it runs, against a real agents-bridge in a
-- temporary AGENTS_BRIDGE_DIR: `driver.press` for a herdr pane agent (`herdr:<pane>@<socket>`)
-- becomes the right `herdr pane send-keys` command, for a `:terminal` agent (`nvim:<job>`) it is
-- sent to the job with chansend, and the driven set follows sidekick starting and stopping agents.
--
--   nvim --headless -u NONE -l dev/test-bridge-driver.lua      (agents-bridge on PATH)
vim.opt.rtp:prepend(vim.fn.getcwd())
package.path = vim.fn.getcwd() .. '/dev/?.lua;' .. package.path
vim.env.HERDR_PANE_ID = 'own-pane'
vim.env.HERDR_SOCKET_PATH = '/tmp/koala-test-herdr.sock'
vim.env.KOALA_EDITOR_NO_BRIDGE = nil

-- a `herdr` that records its arguments
local bin = vim.fn.tempname()
vim.fn.mkdir(bin, 'p')
local herdr_log = vim.fn.tempname()
vim.fn.writefile({ '#!/bin/sh', 'echo "$@" >> ' .. vim.fn.shellescape(herdr_log) }, bin .. '/herdr')
vim.uv.fs_chmod(bin .. '/herdr', tonumber('755', 8))
vim.env.PATH = bin .. ':' .. vim.env.PATH

-- sidekick: one herdr pane agent attached, and a terminal agent in this Neovim
local sessions = { s1 = { backend = 'herdr', herdr_pane_id = 'agent-pane' } }
local terminals = {}
package.loaded['sidekick.cli.session'] = { _attached = sessions }
package.loaded['sidekick.cli.terminal'] = { terminals = terminals }
package.loaded['KoalaVim'] = { conf = { ai = { mux = {} } } }

local daemon = require('agents-bridge-test').new()
daemon.start()
local bridge = require('KoalaVim.utils.ai.bridge')
local editor = require('KoalaVim.utils.ai.bridge_editor')
-- the driver only: no editor.open handling (it would open prompt windows)
bridge.on_state(function(connected)
	if connected then
		editor.refresh()
	end
end)
bridge.start({ state_dir = daemon.dir, autostart = false, name = 'koala-under-test' })

local function wait(what, fn)
	assert(vim.wait(8000, fn, 10), 'timed out waiting for ' .. what)
end
wait('connect', bridge.connected)

local page = dofile(vim.fn.getcwd() .. '/lua/KoalaVim/utils/ai/bridge.lua')
page.start({ state_dir = daemon.dir, autostart = false, name = 'page' })
wait('page connect', page.connected)

local function ops(agent)
	return page.request_sync('agent.ops', { agent = agent }).result.ops
end
local function lines(path)
	return vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
end

-- the terminal agent: a job recording what reaches its stdin
local keys_file = vim.fn.tempname()
vim.cmd.enew()
local job = vim.fn.jobstart({ 'sh', '-c', 'stty raw -echo; cat > ' .. keys_file }, { term = true })
vim.wait(300)
local JOB_AGENT = 'nvim:' .. job
local HERDR_AGENT = 'herdr:agent-pane@/tmp/koala-test-herdr.sock'
terminals.t1 = { job = job }
editor.refresh()

--- A deliver round trip for `agent`: the agent's first editor call marks it "editor seen"; fill
--- then needs a key press, and the agent's next editor call picks the text up.
local function round_trip(agent, env, text, op, presses)
	local f = vim.fn.tempname() .. '.md'
	vim.fn.writefile({ 'x' }, f, 'b')
	daemon.editor(f, env)
	wait('the driver to reach ' .. agent, function()
		return ops(agent).fill == 'editor' -- seen the editor command, and a driver reaches it
	end)
	local reply
	page.request(op, { agent = agent, text = text }, function(res)
		reply = res
	end)
	presses() -- the editor key reached the agent's terminal
	local g = vim.fn.tempname() .. '.md'
	vim.fn.writefile({ 'stale' }, g, 'b')
	assert(daemon.editor(g, env).code == 0)
	assert(table.concat(vim.fn.readfile(g), '\n') == text, 'the text was not delivered')
	wait(op .. ' reply', function()
		return reply ~= nil
	end)
	assert(reply.ok, vim.inspect(reply))
end

-- herdr pane agent: `herdr pane send-keys agent-pane ctrl+g`, then `enter` for a submit
round_trip(HERDR_AGENT, { AGENTS_BRIDGE_AGENT = HERDR_AGENT }, 'to the pane', 'agent.fill', function()
	wait('herdr ctrl+g', function()
		return vim.tbl_contains(lines(herdr_log), 'pane send-keys agent-pane ctrl+g')
	end)
end)
round_trip(HERDR_AGENT, { AGENTS_BRIDGE_AGENT = HERDR_AGENT }, 'send to the pane', 'agent.submit', function()
	wait('herdr ctrl+g again', function()
		return #lines(herdr_log) >= 2
	end)
end)
wait('herdr enter', function()
	return vim.tbl_contains(lines(herdr_log), 'pane send-keys agent-pane enter')
end)
assert(vim.deep_equal(lines(herdr_log)[1], 'pane send-keys agent-pane ctrl+g'), vim.inspect(lines(herdr_log)))
print('herdr: editor -> ctrl+g, enter -> enter')

-- :terminal agent: chansend of Ctrl-G and Enter to the job
local function got()
	local f = io.open(keys_file, 'rb')
	local data = f and f:read('*a') or ''
	if f then
		f:close()
	end
	return data
end
round_trip(JOB_AGENT, { AGENTS_BRIDGE_AGENT = JOB_AGENT }, 'to the job', 'agent.fill', function()
	wait('Ctrl-G in the job', function()
		return got():find('\7', 1, true) ~= nil
	end)
end)
round_trip(JOB_AGENT, { AGENTS_BRIDGE_AGENT = JOB_AGENT }, 'send to the job', 'agent.submit', function()
	wait('second Ctrl-G in the job', function()
		return select(2, got():gsub('\7', '')) >= 2
	end)
end)
wait('Enter in the job', function()
	return got():find('\r', 1, true) ~= nil
end)
print('nvim terminal: editor -> ^G, enter -> ^M via chansend')

-- the set follows sidekick: a stopped agent is no longer driven, a new one is
sessions.s1 = nil
terminals.t1 = nil
editor.refresh()
wait('agents gone from the driven set', function()
	return ops(HERDR_AGENT).fill == nil and ops(JOB_AGENT).fill == nil
end)
sessions.s2 = { backend = 'herdr', herdr_pane_id = 'agent-pane' }
editor.refresh()
wait('agent driven again', function()
	return ops(HERDR_AGENT).fill == 'editor'
end)
-- herdr-app panes are left to the built-in driver
local APP_AGENT = 'app:t9@/tmp/koala-test-hc.sock'
sessions.s3 = { backend = 'herdr_app', hc_terminal = 't9' }
local driven = editor.driven_agents()
assert(driven[HERDR_AGENT] and not driven[APP_AGENT], vim.inspect(vim.tbl_keys(driven)))
assert(driven['herdr:own-pane@/tmp/koala-test-herdr.sock'], 'this Neovim\'s own pane key')
print('driven set follows sidekick; herdr-app left to the built-in driver')

vim.wait(300)
page.stop()
bridge.stop()
vim.fn.jobstop(job)
daemon.stop()
print('Bridge driver: herdr send-keys, chansend, and the driven set passed')
vim.cmd('qa!')
