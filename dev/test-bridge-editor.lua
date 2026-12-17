-- KoalaVim as a bridge editor client: `editor.open` opens the prompt split and claims the
-- agent; the open buffer follows the draft (put on focus lost / hold, get on focus gained as
-- one undo step, a diff split on conflict); closing it sends `agent.fill`, which comes back
-- as the agent's next `$EDITOR` call and the bridge's `driver.press` sends Ctrl-G to the Neovim terminal.
--
--   nvim --headless -u NONE -l dev/test-bridge-editor.lua      (a real agents-bridge on PATH, in a temporary AGENTS_BRIDGE_DIR)
vim.opt.rtp:prepend(vim.fn.getcwd())
package.path = vim.fn.getcwd() .. '/dev/?.lua;' .. package.path
package.loaded['KoalaVim'] = { conf = { ai = { mux = {}, edit_prompt_layout = 'bottom-30%', inline_float = { min_width = 20, min_height = 5 } } } }
package.loaded['sidekick.cli.picker'] = { get = function() return {} end, opts = function() return {} end }
vim.env.HERDR_PANE_ID = 'own-pane' -- this Neovim's pane: its terminal agents carry its key
vim.env.HERDR_SOCKET_PATH = '/tmp/koala-test-herdr.sock'
vim.env.KOALA_EDITOR_NO_BRIDGE = nil

local daemon = require('agents-bridge-test').new()
daemon.start()
local ENV = { HERDR_PANE_ID = 'own-pane', HERDR_SOCKET_PATH = '/tmp/koala-test-herdr.sock' }
local AGENT = 'herdr:own-pane@/tmp/koala-test-herdr.sock'

local function wait(what, fn)
	assert(vim.wait(8000, fn, 10), 'timed out waiting for ' .. what)
end
local function lines(buf)
	return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local bridge = require('KoalaVim.utils.ai.bridge')
local editor = require('KoalaVim.utils.ai.bridge_editor')
editor.setup({ state_dir = daemon.dir, autostart = false, name = 'koala-under-test' })
wait('connect', bridge.connected)
assert(editor.own_key() == AGENT, tostring(editor.own_key()))

-- a second client plays the page
local page = dofile(vim.fn.getcwd() .. '/lua/KoalaVim/utils/ai/bridge.lua')
page.start({ state_dir = daemon.dir, autostart = false, name = 'page' })
wait('page connect', page.connected)
local function page_draft()
	return page.request_sync('draft.get', { agent = AGENT }).result
end
local function page_put(text)
	local r = page.request_sync('draft.put', { agent = AGENT, text = text, base = page_draft().rev })
	assert(r.ok, vim.inspect(r))
end

-- the agent runs in a Neovim terminal that records the keys pressed in it
local keys_file = vim.fn.tempname()
vim.cmd.enew()
vim.fn.jobstart({ 'sh', '-c', 'stty raw -echo; cat > ' .. keys_file }, { term = true })
local term_buf = vim.api.nvim_get_current_buf()
vim.wait(300)

-- Ctrl-G in the agent: `agents-bridge editor` -> editor.open -> the prompt split, claimed
local box = vim.fn.tempname() .. '.md'
vim.fn.writefile({ 'box text' }, box, 'b')
assert(daemon.editor(box, ENV).code == 0)
wait('the prompt buffer', function()
	local edit = editor.edit_of(AGENT)
	return edit and edit.bufid and vim.fn.bufwinid(edit.bufid) ~= -1
end)
local edit = editor.edit_of(AGENT)
assert(vim.deep_equal(lines(edit.bufid), { 'box text' }), vim.inspect(lines(edit.bufid)))
local claims = page.request_sync('subscribe', { agent = AGENT }).result.claims
assert(claims[AGENT] == 'koala-under-test', vim.inspect(claims))
-- a second editor.open for the claimed agent focuses the open buffer instead of another
vim.api.nvim_set_current_win(vim.fn.bufwinid(term_buf))
assert(daemon.editor(box, ENV).code == 0)
wait('focus of the open buffer', function()
	return vim.api.nvim_get_current_buf() == edit.bufid
end)
assert(editor.edit_of(AGENT) == edit)

-- draft.get on FocusGained: the buffer takes the page's text as one undo step
page_put('from the page')
vim.api.nvim_exec_autocmds('FocusGained', {})
wait('the buffer to follow the draft', function()
	return vim.deep_equal(lines(edit.bufid), { 'from the page' })
end)
vim.api.nvim_buf_call(edit.bufid, function()
	vim.cmd('silent undo')
end)
assert(vim.deep_equal(lines(edit.bufid), { 'box text' }), 'one undo should restore: ' .. vim.inspect(lines(edit.bufid)))
vim.api.nvim_buf_call(edit.bufid, function()
	vim.cmd('silent redo')
end)
assert(vim.deep_equal(lines(edit.bufid), { 'from the page' }))

-- draft.put on FocusLost
vim.api.nvim_buf_set_lines(edit.bufid, 0, -1, false, { 'typed here' })
vim.api.nvim_exec_autocmds('FocusLost', {})
wait('draft.put on FocusLost', function()
	return page_draft().text == 'typed here'
end)

-- CursorHold writes too, but at most every 2 s
vim.api.nvim_buf_set_lines(edit.bufid, 0, -1, false, { 'held' })
edit.last_put = vim.uv.now() - 3000
vim.api.nvim_exec_autocmds('CursorHold', { buffer = edit.bufid })
wait('draft.put on CursorHold', function()
	return page_draft().text == 'held'
end)
vim.api.nvim_buf_set_lines(edit.bufid, 0, -1, false, { 'held again' })
vim.api.nvim_exec_autocmds('CursorHold', { buffer = edit.bufid })
vim.wait(300)
assert(page_draft().text == 'held', 'CursorHold within 2 s must not put')
vim.api.nvim_exec_autocmds('BufLeave', { buffer = edit.bufid })
wait('draft.put on BufLeave', function()
	return page_draft().text == 'held again'
end)

-- both sides changed: the other side opens in a diff split, and what stays is the buffer's
page_put('page side')
vim.api.nvim_buf_set_lines(edit.bufid, 0, -1, false, { 'buffer side' })
vim.api.nvim_exec_autocmds('FocusGained', {})
wait('the diff split', function()
	return edit.conflict ~= nil
end)
assert(vim.deep_equal(lines(edit.conflict.buf), { 'page side' }))
assert(vim.wo[vim.fn.bufwinid(edit.bufid)].diff)
vim.api.nvim_win_close(edit.conflict.win, true)
assert(edit.conflict == nil)
vim.api.nvim_exec_autocmds('FocusLost', {})
wait('the kept text to go out', function()
	return page_draft().text == 'buffer side'
end)

-- closing: the text goes to the draft and agent.fill; the bridge presses Ctrl-G in our terminal
vim.api.nvim_buf_set_lines(edit.bufid, 0, -1, false, { 'final', 'text' })
vim.api.nvim_win_close(vim.fn.bufwinid(edit.bufid), true)
wait('the edit to end', function()
	return editor.edit_of(AGENT) == nil
end)
wait('Ctrl-G in the terminal', function()
	local f = io.open(keys_file, 'rb')
	local got = f and f:read('*a') or ''
	if f then
		f:close()
	end
	return got:find('\7', 1, true) ~= nil
end)
claims = page.request_sync('subscribe', { agent = AGENT }).result.claims
assert(claims[AGENT] == nil, 'the claim should be released: ' .. vim.inspect(claims))
assert(page_draft().text == 'final\ntext')
local second = vim.fn.tempname() .. '.md'
vim.fn.writefile({ 'stale' }, second, 'b')
assert(daemon.editor(second, ENV).code == 0)
assert(table.concat(vim.fn.readfile(second), '\n') == 'final\ntext', 'the edited text was not handed back')

vim.wait(300) -- let the fill reply land before tearing down
page.stop()
bridge.stop()
daemon.stop()
print('Bridge editor: editor.open, claim, undoable draft.get, draft.put, hold debounce, conflict diff, fill on close passed')
vim.cmd('qa!')
