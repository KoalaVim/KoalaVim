-- agents-bridge client against a real `agents-bridge serve` in a temporary AGENTS_BRIDGE_DIR:
-- connects, subscribes, gets `draft.changed` and `editor.open`, answers `driver.press`
-- (`editor`, `enter`), starts the bridge itself when none is running (once), and reconnects
-- after the bridge restarts.
--
--   nvim --headless -u NONE -l dev/test-bridge.lua      (agents-bridge on PATH)
vim.opt.rtp:prepend(vim.fn.getcwd())
package.path = vim.fn.getcwd() .. '/dev/?.lua;' .. package.path
local daemon = require('agents-bridge-test').new()
daemon.start()

local function client(name, opts)
	local bridge = dofile(vim.fn.getcwd() .. '/lua/KoalaVim/utils/ai/bridge.lua') -- own state per client
	bridge.start(vim.tbl_extend('force', { state_dir = daemon.dir, name = name, autostart = false }, opts or {}))
	assert(vim.wait(5000, bridge.connected, 10), name .. ' did not connect')
	return bridge
end

local AGENT = 'herdr:test-pane@/tmp/koala-test-herdr.sock'
local ENV = { HERDR_PANE_ID = 'test-pane', HERDR_SOCKET_PATH = '/tmp/koala-test-herdr.sock' }
local function wait(what, fn)
	assert(vim.wait(8000, fn, 10), 'timed out waiting for ' .. what)
end

-- the state dir: the override, then the platform default (SPEC 4.1)
do
	local b = dofile(vim.fn.getcwd() .. '/lua/KoalaVim/utils/ai/bridge.lua')
	assert(b.state_dir() == daemon.dir)
	vim.env.AGENTS_BRIDGE_DIR = ''
	local sys = vim.uv.os_uname().sysname
	local want = sys == 'Darwin' and (vim.uv.os_homedir() .. '/Library/Application Support/agents-bridge')
		or ((vim.env.XDG_STATE_HOME ~= '' and vim.env.XDG_STATE_HOME or (vim.uv.os_homedir() .. '/.local/state')) .. '/agents-bridge')
	assert(b.state_dir() == want, b.state_dir())
	vim.env.AGENTS_BRIDGE_DIR = daemon.dir
end

local a, b = client('test-a'), client('test-b')
local events, presses, opens = {}, {}, {}
a.on('draft.changed', function(agent, data)
	table.insert(events, { agent, data })
end)
a.on('editor.open', function(agent, data)
	table.insert(opens, { agent, data })
end)
a.set_subscriptions({ AGENT })
local function press_fn(agent, key)
	table.insert(presses, { agent, key })
	return true
end
a.set_driver({ AGENT }, press_fn)
-- like bridge_editor: re-register from the on-connect callback, which also runs restore()
a.on_state(function(connected)
	if connected then
		a.set_driver({ AGENT }, press_fn)
	end
end)

-- draft.get / draft.put from another client reach the subscriber as draft.changed
local got = b.request_sync('draft.get', { agent = AGENT })
assert(got.ok, vim.inspect(got))
local put = b.request_sync('draft.put', { agent = AGENT, text = 'hello', base = got.result.rev })
assert(put.ok and put.result.text == 'hello', vim.inspect(put))
wait('draft.changed', function()
	for _, e in ipairs(events) do
		if e[2].text == 'hello' then
			return true
		end
	end
end)
local last = events[#events]
assert(last[1] == AGENT and last[2].text == 'hello' and last[2].rev == put.result.rev, vim.inspect(events))
-- a stale base is a conflict carrying the current text
local stale = b.request_sync('draft.put', { agent = AGENT, text = 'late', base = got.result.rev })
assert(b.is_conflict(stale) and stale.error.data.text == 'hello', vim.inspect(stale))

-- `agents-bridge editor` from the agent's pane: the subscribed client gets editor.open. The draft
-- ("hello", put above) is newer than the box, so the draft's text wins (SPEC 10.3.1)
local file = vim.fn.tempname() .. '.md'
vim.fn.writefile({ 'from the box' }, file, 'b')
local r = daemon.editor(file, ENV)
assert(r.code == 0, vim.inspect(r))
wait('editor.open', function()
	return #opens > 0
end)
assert(opens[1][1] == AGENT and opens[1][2].text == 'hello', vim.inspect(opens))

-- agent.fill over the editor path: the bridge presses `editor` through our driver, and the
-- agent's next editor call is handed the text
local filled
b.fill(AGENT, 'filled by b', function(res)
	filled = res
end)
wait('driver.press', function()
	return #presses > 0
end)
assert(presses[1][1] == AGENT and presses[1][2] == 'editor', vim.inspect(presses))
local file2 = vim.fn.tempname() .. '.md'
vim.fn.writefile({ 'stale' }, file2, 'b')
assert(daemon.editor(file2, ENV).code == 0)
assert(table.concat(vim.fn.readfile(file2), '\n') == 'filled by b', 'the file was not written')
wait('fill reply', function()
	return filled ~= nil
end)
assert(filled.ok, vim.inspect(filled))

-- agent.submit: deliver, then `enter` through the driver
presses = {}
local submitted
b.request('agent.submit', { agent = AGENT, text = 'send me' }, function(res)
	submitted = res
end)
wait('editor press for submit', function()
	return #presses > 0
end)
local file3 = vim.fn.tempname() .. '.md'
vim.fn.writefile({ 'x' }, file3, 'b')
assert(daemon.editor(file3, ENV).code == 0)
wait('enter press', function()
	return #presses > 1
end)
assert(presses[1][2] == 'editor' and presses[2][2] == 'enter', vim.inspect(presses))
wait('submit reply', function()
	return submitted ~= nil
end)
assert(submitted.ok, vim.inspect(submitted))

-- reconnect: the bridge restarts (new port and token), the clients come back, resubscribe and re-register
local old = daemon.info()
daemon.stop()
wait('disconnect', function()
	return not a.connected()
end)
daemon.start()
wait('reconnect', function()
	return a.connected() and b.connected()
end)
local new = daemon.info()
assert(new.token ~= old.token, 'the token is new on every start')
presses, opens = {}, {}
wait('subscribe restored', function()
	local file4 = vim.fn.tempname() .. '.md'
	vim.fn.writefile({ 'again' }, file4, 'b')
	daemon.editor(file4, ENV)
	return #opens > 0
end)
b.fill(AGENT, 'after restart')
wait('driver restored', function()
	return #presses > 0
end)
a.stop()
b.stop()

-- no bridge running: the client starts `agents-bridge serve --detach` itself, once per session
daemon.stop()
local c = client('test-auto', { autostart = true })
assert(daemon.info().pid, 'bridge.json written by the client-started bridge')
local auto_token = daemon.info().token
daemon.stop()
wait('disconnect', function()
	return not c.connected()
end)
vim.wait(1500, c.connected, 20)
assert(not c.connected(), 'a second start must not happen in the same session')
c.stop()

-- `agent.*` ops wait longer than the default timeout (the editor path answers late); other ops do not
do
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, 'p')
	local server = assert(vim.uv.new_tcp())
	assert(server:bind('127.0.0.1', 0))
	local conns = {}
	server:listen(8, function()
		local sock = assert(vim.uv.new_tcp())
		server:accept(sock)
		table.insert(conns, sock)
		local buf = ''
		sock:read_start(function(_, chunk)
			buf = buf .. (chunk or '')
			for line in buf:gmatch('[^\n]+') do
				local m = vim.json.decode(line)
				local reply = vim.json.encode({ t = 'res', id = m.id, ok = true, result = { rev = 0, text = '', session = 's' } }) .. '\n'
				local delay = m.op == 'hello' and 0 or 300
				local t = assert(vim.uv.new_timer())
				t:start(delay, 0, function()
					t:close()
					if not sock:is_closing() then
						sock:write(reply)
					end
				end)
			end
			buf = ''
		end)
	end)
	local port = server:getsockname().port
	vim.fn.writefile({ vim.json.encode({ port = port, token = 'tok', pid = 1, editor = 'x' }) }, dir .. '/bridge.json')
	local slow = client('test-slow', { state_dir = dir, timeout_ms = 100, agent_timeout_ms = 1500 })
	local draft = slow.request_sync('draft.get', { agent = AGENT })
	assert(not draft.ok and draft.error.code == 'unavailable', 'a plain op must time out at the default')
	local fill = slow.request_sync('agent.fill', { agent = AGENT, text = 'x' })
	assert(fill.ok, 'an agent.* op must outlive the default timeout')
	slow.stop()
	for _, c in ipairs(conns) do
		c:close()
	end
	server:close()
end

-- the log: every step is traced with a timestamp, and neither the token nor prompt text is in it
do
	local text = table.concat(vim.fn.readfile(daemon.log_path), '\n')
	for _, want in ipairs({
		'^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%.%d%d%dZ %[koalavim pid=%d+%] ',
		'hello as "test%-a"',
		'hello ok session=',
		'driver%.register ',
		'driver%.press received agent=' .. vim.pesc(AGENT) .. ' key=editor: ',
		'event editor%.open agent=',
		'disconnected: ',
		'reconnect in %d+ ms',
		'starting bridge: .* serve %-%-detach .*why: no bridge%.json',
		'serve %-%-detach returned code=0',
	}) do
		assert(text:find(want), 'koalavim-agents-bridge.log lacks ' .. want .. '\n' .. text)
	end
	-- each driver.register is logged once (first connect, then once after the restart), with one request line each
	local _, registers = text:gsub('driver%.register ' .. vim.pesc(AGENT), '')
	assert(registers == 2, 'driver.register logged ' .. registers .. ' times, want 2\n' .. text)
	local _, reqs = text:gsub('request driver%.register ok', '')
	assert(reqs == 2, 'request driver.register logged ' .. reqs .. ' times, want 2\n' .. text)
	for _, token in ipairs({ old.token, new.token, auto_token }) do
		assert(not text:find(token, 1, true), 'the token is in the log')
	end
	assert(not text:find('after restart', 1, true), 'prompt text is in the log')
end

print('Bridge client: state dir, hello+token, draft.changed, editor.open, driver.press (editor, enter), reconnect and auto-start passed')
daemon.stop()
vim.cmd('qa!')
