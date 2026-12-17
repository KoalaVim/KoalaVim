-- The light prompt pane (`kv --edit-prompt --pane`, bridge_editor.setup_prompt_pane) against a real
-- `agents-bridge serve` in a temporary AGENTS_BRIDGE_DIR, with a stub `herdr` that plays the agent
-- (it runs `agents-bridge editor` when the bridge presses Ctrl-G). Each scenario is a Neovim of its
-- own, as the pane is one per process; this file runs them all and checks what they left behind.
--
--   nvim --headless -u NONE -l dev/test-edit-prompt-pane.lua      (agents-bridge on PATH)
vim.opt.rtp:prepend(vim.fn.getcwd())
package.path = vim.fn.getcwd() .. '/dev/?.lua;' .. package.path
package.loaded['KoalaVim'] = { conf = { ai = { mux = {} } } }
package.loaded['sidekick.cli.picker'] = { get = function() return {} end, opts = function() return {} end }

local AGENT_PANE, SOCKET = 'agent-pane', '/tmp/koala-test-herdr.sock'
local AGENT = ('herdr:%s@%s'):format(AGENT_PANE, SOCKET)
local ENV = { HERDR_PANE_ID = AGENT_PANE, HERDR_SOCKET_PATH = SOCKET }

local function wait(what, fn, ms)
	assert(vim.wait(ms or 8000, fn, 10), 'timed out waiting for ' .. what)
end

local function read(path)
	local f = io.open(path, 'rb')
	if not f then
		return nil
	end
	local s = f:read('*a')
	f:close()
	return s
end

-------------------------------------------------------------------------------- scenario (child)

local scenario = arg and arg[1]
if scenario then
	local lines = function(buf)
		return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	end
	local file = vim.env.TEST_PROMPT_FILE
	local ready_fifo = vim.env.KOALA_EDIT_PROMPT_READY
	vim.cmd.edit(file)
	local bufid = vim.api.nvim_get_current_buf()
	local editor = require('KoalaVim.utils.ai.bridge_editor')
	local bridge = require('KoalaVim.utils.ai.bridge')

	-- `kv` has its end of the FIFO open before the pane starts: so do we
	local ready, fd
	if ready_fifo then
		fd = vim.uv.fs_open(ready_fifo, vim.uv.constants.O_RDWR + vim.uv.constants.O_NONBLOCK, 438)
	end
	local function got_ready()
		if fd and not ready then
			local data = vim.uv.fs_read(fd, 64)
			if data and data ~= '' then
				ready = vim.trim(data)
			end
		end
		return ready ~= nil
	end
	editor.setup_prompt_pane({ state_dir = vim.env.AGENTS_BRIDGE_DIR, name = 'edit-prompt-under-test', connect_timeout_ms = 1500 })

	local function agent_call()
		-- the agent's `$EDITOR` call; a fallback (nobody took it) exits 1
		return vim.system({ require('agents-bridge-test').exe(), 'editor', file }, {
			text = true,
			env = vim.tbl_extend('force', ENV, { AGENTS_BRIDGE_FALLBACK_EDITOR = 'false' }),
		}):wait(15000)
	end

	if scenario == 'nobridge' then
		wait('nobridge', got_ready)
		assert(ready == 'nobridge', tostring(ready))
		os.exit(0)
	end

	wait('ready', got_ready)
	assert(ready == 'ready', tostring(ready))
	assert(bridge.connected())

	if scenario == 'direct-marker' then
		-- `kv` gave up on the hand-off: the pane leaves the bridge, and a later call is not routed here
		local marker = vim.fs.joinpath(vim.fs.dirname(vim.env.KOALA_EDIT_PROMPT_DONE), 'direct')
		io.open(marker, 'w'):close()
		wait('leaving the bridge', function()
			return not bridge.connected()
		end)
		assert(agent_call().code == 1, 'the call must not be routed to a pane that left')
		os.exit(0)
	end

	-- the agent's call is routed to the pane: `opened`, the agent released
	local call = agent_call()
	assert(call.code == 0, 'the bridge did not answer opened: ' .. vim.inspect(call))
	wait('editor.open', function()
		return editor.prompt_pane_active()
	end)
	local edit = editor.edit_of(AGENT)
	assert(edit and edit.bufid == bufid, 'the file buffer is the edit')
	assert(vim.deep_equal(lines(bufid), { 'box text' }), vim.inspect(lines(bufid)))
	assert(vim.bo[bufid].buftype == 'acwrite' and not vim.bo[bufid].modified)

	-- a second client plays the web composer
	local page = dofile(vim.fn.getcwd() .. '/lua/KoalaVim/utils/ai/bridge.lua')
	page.start({ state_dir = vim.env.AGENTS_BRIDGE_DIR, autostart = false, name = 'page' })
	wait('page connect', page.connected)
	local function page_draft()
		return page.request_sync('draft.get', { agent = AGENT }).result
	end
	local function page_put(text)
		local r = page.request_sync('draft.put', { agent = AGENT, text = text, base = page_draft().rev })
		assert(r.ok, vim.inspect(r))
	end
	local claims = page.request_sync('subscribe', { agent = AGENT }).result.claims
	assert(claims[AGENT] == 'edit-prompt-under-test', vim.inspect(claims))

	if scenario == 'unchanged' then
		vim.cmd('q')
		wait('the pane to quit', function()
			return false
		end, 10000)
		os.exit(3) -- still running: the pane did not quit
	end

	-- the composer's edit shows when focus returns, as one undo step
	page_put('from the page')
	vim.api.nvim_exec_autocmds('FocusGained', {})
	wait('the buffer to follow the draft', function()
		return vim.deep_equal(lines(bufid), { 'from the page' })
	end)
	vim.api.nvim_buf_call(bufid, function()
		vim.cmd('silent undo')
	end)
	assert(vim.deep_equal(lines(bufid), { 'box text' }), 'one undo restores: ' .. vim.inspect(lines(bufid)))
	vim.api.nvim_buf_call(bufid, function()
		vim.cmd('silent redo')
	end)

	-- the pane's edit shows on the page when focus leaves
	vim.api.nvim_buf_set_lines(bufid, 0, -1, false, { 'typed here' })
	vim.api.nvim_exec_autocmds('FocusLost', {})
	wait('draft.put on FocusLost', function()
		return page_draft().text == 'typed here'
	end)

	-- both sides changed: the other side in a diff split, the buffer untouched
	page_put('page side')
	vim.api.nvim_buf_set_lines(bufid, 0, -1, false, { 'buffer side' })
	vim.api.nvim_exec_autocmds('FocusGained', {})
	wait('the diff split', function()
		return edit.conflict ~= nil
	end)
	assert(vim.deep_equal(lines(edit.conflict.buf), { 'page side' }))
	assert(vim.deep_equal(lines(bufid), { 'buffer side' }))
	vim.api.nvim_win_close(edit.conflict.win, true)

	vim.api.nvim_buf_set_lines(bufid, 0, -1, false, { 'final', 'text' })
	if scenario == 'fill-fails' then
		vim.cmd('q')
		-- the agent never takes the fill: the pane stays, with the text
		wait('the failure to show', function()
			return editor.edit_of(AGENT) == nil and not editor.prompt_pane_active()
		end, 20000)
		wait('the text in the window', function()
			return vim.api.nvim_win_get_buf(0) == bufid
		end)
		assert(vim.deep_equal(lines(bufid), { 'final', 'text' }))
		assert(vim.deep_equal(vim.fn.getreg('"', 1, true), { 'final', 'text' }), 'the text is in the register')
		os.exit(0)
	end
	-- `:q` on a modified buffer sends the text, shows a status, and quits when the fill is delivered
	vim.cmd('q')
	assert(#vim.api.nvim_list_wins() >= 1, 'the process stays until the fill is done')
	vim.wait(20000, function()
		return false
	end)
	os.exit(4) -- did not quit by itself
end

-------------------------------------------------------------------------------- runner

local daemon = require('agents-bridge-test').new()
vim.env.AGENTS_BRIDGE_ROUND_TRIP_MS = '3000' -- a fill nobody takes fails fast
daemon.start()

local bin = vim.fn.tempname()
vim.fn.mkdir(bin, 'p')
local herdr_log = vim.fn.tempname()
local agent_file = vim.fn.tempname() .. '.md'
-- `herdr pane send-keys <pane> ctrl+g`: the agent runs its `$EDITOR`, unless told not to
vim.fn.writefile({
	'#!/bin/sh',
	'echo "$@" >> ' .. vim.fn.shellescape(herdr_log),
	'if [ "$1 $2 $4" = "pane send-keys ctrl+g" ] && [ -z "$STUB_NO_AGENT" ]; then',
	'  ( export HERDR_PANE_ID=' .. AGENT_PANE .. ' HERDR_SOCKET_PATH=' .. SOCKET,
	'    AGENTS_BRIDGE_FALLBACK_EDITOR=false ' .. vim.fn.shellescape(require('agents-bridge-test').exe()) .. ' editor "$STUB_AGENT_FILE"',
	'    echo $? > "$STUB_AGENT_FILE.rc" ) 2> "$STUB_AGENT_FILE.err" &',
	'fi',
}, bin .. '/herdr')
vim.uv.fs_chmod(bin .. '/herdr', tonumber('755', 8))

local page = dofile(vim.fn.getcwd() .. '/lua/KoalaVim/utils/ai/bridge.lua')
page.start({ state_dir = daemon.dir, autostart = false, name = 'runner' })
wait('runner connect', page.connected)

--- Run one scenario Neovim; returns its exit code and output.
local function run(name, extra)
	local rdir = vim.fn.tempname()
	vim.fn.mkdir(rdir, 'p')
	local ready, done = rdir .. '/ready', rdir .. '/done'
	assert(vim.system({ 'mkfifo', ready, done }):wait().code == 0)
	vim.fn.writefile({ 'box text' }, agent_file, 'b')
	vim.fn.delete(agent_file .. '.rc')
	vim.fn.delete(herdr_log)
	local env = vim.tbl_extend('force', {
		PATH = bin .. ':' .. vim.env.PATH,
		AGENTS_BRIDGE_DIR = daemon.dir,
		KOALA_BRIDGE_LOG = daemon.log_path,
		KOALA_EDIT_PROMPT_AGENT = AGENT,
		KOALA_EDIT_PROMPT_READY = ready,
		KOALA_EDIT_PROMPT_DONE = done,
		TEST_PROMPT_FILE = agent_file,
		STUB_AGENT_FILE = agent_file,
	}, extra or {})
	local res = vim.system(
		{ vim.v.progpath, '--headless', '-u', 'NONE', '--cmd', 'set rtp^=' .. vim.fn.getcwd(), '-l', debug.getinfo(1, 'S').source:sub(2), name },
		{ text = true, env = env }
	):wait(60000)
	return res
end

local function check(name, res)
	assert(
		res.code == 0,
		('scenario %s failed (exit %s):\n%s\n%s\n-- bridge client log --\n%s'):format(
			name,
			tostring(res.code),
			res.stdout or '',
			res.stderr or '',
			table.concat(vim.fn.readfile(daemon.log_path), '\n'):sub(-1500)
				.. '\n-- stub herdr --\n'
				.. (read(herdr_log) or '(none)')
				.. (read(agent_file .. '.err') or '')
		)
	)
end

local function presses()
	local n = 0
	for _, l in ipairs(vim.fn.readfile(herdr_log)) do
		if l == 'pane send-keys ' .. AGENT_PANE .. ' ctrl+g' then
			n = n + 1
		end
	end
	return n
end

-- changed close: the draft and the agent's box get the text, the pane quits by itself, and the
-- bridge pressed Ctrl-G through the herdr driver the pane registered
check('changed', run('changed'))
wait('the agent to take the fill', function()
	return read(agent_file .. '.rc') ~= nil
end)
assert(vim.trim(read(agent_file .. '.rc')) == '0', 'the agent call after the press: ' .. tostring(read(agent_file .. '.rc')))
assert(table.concat(vim.fn.readfile(agent_file), '\n') == 'final\ntext', 'the agent file: ' .. table.concat(vim.fn.readfile(agent_file), '|'))
assert(presses() == 1, 'one Ctrl-G press: ' .. table.concat(vim.fn.readfile(herdr_log), '|'))
local draft = page.request_sync('draft.get', { agent = AGENT }).result
assert(draft.text == 'final\ntext', vim.inspect(draft))
local claims = page.request_sync('subscribe', { agent = AGENT }).result.claims
assert(claims[AGENT] == nil, 'the claim is released when the pane is gone: ' .. vim.inspect(claims))
print('changed close: fill delivered through the herdr driver, pane quit, draft updated')

-- unchanged close: nothing is sent
check('unchanged', run('unchanged'))
assert(vim.fn.filereadable(herdr_log) == 0 or presses() == 0, 'no fill, no Ctrl-G')
assert(read(agent_file .. '.rc') == nil)
print('unchanged close: no fill, pane quit')

-- a fill the agent never takes: the pane stays with the text
check('fill-fails', run('fill-fails', { STUB_NO_AGENT = '1' }))
print('failed fill: the pane keeps the text')

-- `kv` asked for direct editing: the pane leaves the bridge
check('direct-marker', run('direct-marker'))
print('direct marker: the pane leaves the bridge')

-- no bridge.json: `nobridge` goes to kv at once
do
	local empty = vim.fn.tempname()
	vim.fn.mkdir(empty, 'p')
	check('nobridge', run('nobridge', { AGENTS_BRIDGE_DIR = empty }))
	print('no bridge: nobridge signalled')
end

-- direct mode: no agent, closing writes the file (`kv --edit-prompt` without a bridge)
do
	local f = vim.fn.tempname() .. '.md'
	vim.fn.writefile({ 'plain' }, f, 'b')
	local script = vim.fn.tempname() .. '.lua'
	vim.fn.writefile({
		'vim.opt.rtp:prepend(vim.fn.getcwd())',
		"package.loaded['KoalaVim'] = { conf = { ai = { mux = {} } } }",
		"package.loaded['sidekick.cli.picker'] = { get = function() return {} end, opts = function() return {} end }",
		"vim.cmd.edit(vim.env.TEST_PROMPT_FILE)",
		"require('KoalaVim.utils.ai.bridge_editor').setup_prompt_pane()",
		"vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'edited directly' })",
		"vim.cmd('q')",
		"vim.wait(2000, function() return false end)",
		"os.exit(5)",
	}, script)
	local res = vim.system(
		{ vim.v.progpath, '--headless', '-u', 'NONE', '-l', script },
		{ text = true, env = { TEST_PROMPT_FILE = f, KOALA_EDIT_PROMPT_AGENT = '' } }
	):wait(30000)
	-- `:q` on a modified buffer in direct mode writes it and quits normally
	assert(res.code == 0 or res.code == 5, vim.inspect(res))
	assert(table.concat(vim.fn.readfile(f), '\n') == 'edited directly', 'the file: ' .. table.concat(vim.fn.readfile(f), '|'))
	print('direct mode: closing writes the file')
end

page.stop()
daemon.stop()
print('Edit-prompt pane: ready handshake, editor.open, sync both ways, conflict diff, fill/no fill, failed fill, direct, no bridge passed')
vim.cmd('qa!')
