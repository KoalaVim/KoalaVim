-- Run from the repository root with: nvim --headless -u NONE -l dev/test-editor-zoom.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local general = require('KoalaVim.utils.ai.general')
local calls, zoomed
package.loaded['sidekick.util'] = {
	exec = function(cmd)
		if cmd[3] == 'layout' then
			return true, vim.json.encode({ result = { layout = { zoomed = zoomed } } })
		end
		calls[#calls + 1] = { cmd[3], cmd[4], cmd[5] }
		return true
	end,
}
local function stub_upvalue(name, replacement)
	for i = 1, 100 do
		local found = debug.getupvalue(general.open_editor_file, i)
		if not found then
			break
		end
		if found == name then
			debug.setupvalue(general.open_editor_file, i, replacement)
			return
		end
	end
	error('Missing upvalue: ' .. name)
end
local host = require('KoalaVim.utils.ai.host')
host.focus = function(pane)
	calls[#calls + 1] = { 'focus', pane }
end
stub_upvalue('open_prompt_win', function(buf)
	vim.cmd.vsplit()
	vim.api.nvim_win_set_buf(0, buf)
	return vim.api.nvim_get_current_win()
end)
stub_upvalue('setup_prompt_split', function() end)
stub_upvalue('signal_editor_pipe', function()
	calls[#calls + 1] = { 'signal' }
end)
vim.env.HC_TERMINAL_ID = nil
vim.env.HERDR_PANE_ID = 'editor'
for _, initial_zoom in ipairs({ true, false }) do
	calls, zoomed = {}, initial_zoom
	local file = vim.fn.tempname()
	vim.fn.writefile({ 'prompt' }, file)
	general.open_editor_file(file, 'test-pipe', 'agent')
	assert(vim.wait(1000, function()
		return vim.api.nvim_get_current_buf() == vim.fn.bufnr(file)
	end, 10))
	if initial_zoom then
		assert(vim.deep_equal(calls, { { 'zoom', 'agent', '--off' }, { 'focus', 'editor' } }))
	else
		assert(vim.deep_equal(calls, { { 'focus', 'editor' } }))
	end
	vim.api.nvim_win_close(0, true)
	if initial_zoom then
		assert(vim.deep_equal(calls, {
			{ 'zoom', 'agent', '--off' },
			{ 'focus', 'editor' },
			{ 'signal' },
			{ 'zoom', 'agent', '--on' },
		}))
	else
		assert(vim.deep_equal(calls, { { 'focus', 'editor' }, { 'signal' }, { 'focus', 'agent' } }))
	end
	vim.fn.delete(file)
end
print('Editor round-trip unzooms before focusing Neovim, restores agent zoom, and preserves unzoomed layouts')

vim.opt.rtp:prepend(vim.fn.fnamemodify('../alpha-nvim', ':p'))
require('alpha').setup({ layout = { { type = 'text', val = 'Dashboard' } }, opts = { autostart = false } })

-- A proxy opened from Alpha replaces it and can be closed as the last window.
calls, zoomed = {}, false
_G.CLOSE_KOALA_DASHBOARD = function() end
vim.bo.filetype = 'alpha'
vim.bo.bufhidden = 'wipe'
local dashboard_buf = vim.api.nvim_get_current_buf()
local file = vim.fn.tempname()
vim.fn.writefile({ 'original' }, file)
general.open_editor_file(file, 'last-window-pipe', 'agent')
assert(vim.wait(1000, function()
	return vim.api.nvim_get_current_buf() == vim.fn.bufnr(file)
end, 10))
assert(not vim.api.nvim_buf_is_valid(dashboard_buf))
assert(#vim.api.nvim_list_wins() == 1)
assert(vim.b.koala_editor_proxy)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'edited' })
require('KoalaVim.utils.splits').close()
assert(#vim.api.nvim_list_wins() == 1)
assert(not vim.b.koala_editor_proxy)
assert(vim.bo.filetype == 'alpha')
assert(vim.deep_equal(vim.fn.readfile(file), { 'edited' }))
assert(vim.deep_equal(calls, { { 'focus', 'editor' }, { 'signal' }, { 'focus', 'agent' } }))
vim.fn.delete(file)
print('Proxy replaces Alpha; closing its last window saves the edit, releases the agent, and keeps Neovim open')

for _, command in ipairs({ 'quit', 'wq' }) do
	calls, zoomed = {}, false
	local prompt_file = vim.fn.tempname()
	vim.fn.writefile({ 'original' }, prompt_file)
	general.open_editor_file(prompt_file, 'quit-pipe', 'agent')
	assert(vim.wait(1000, function()
		return vim.api.nvim_get_current_buf() == vim.fn.bufnr(prompt_file)
	end, 10))
	assert(#vim.api.nvim_list_wins() == 1)
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'applied via ' .. command })
	vim.cmd[command]()
	assert(#vim.api.nvim_list_wins() == 1)
	assert(vim.bo.filetype == 'alpha')
	assert(vim.deep_equal(vim.fn.readfile(prompt_file), { 'applied via ' .. command }))
	assert(vim.deep_equal(calls, { { 'focus', 'editor' }, { 'signal' }, { 'focus', 'agent' } }))
	vim.fn.delete(prompt_file)
end
print('Closing the last proxy with split-close, :q, or :wq applies the edit and returns to Alpha')

-- herdr-app: the nvim-aware mod handles zoom; Neovim names the agent and itself.
vim.env.HERDR_PANE_ID = nil
vim.env.HC_TERMINAL_ID = 't1'
local system = vim.system
local app = {}
vim.system = function(cmd, _, on_exit)
	app[#app + 1] = table.concat(cmd, ' ')
	if on_exit then
		on_exit({ code = 0 })
	end
	return {
		wait = function()
			return { code = 0 }
		end,
	}
end
calls = {}
local app_file = vim.fn.tempname()
vim.fn.writefile({ 'prompt' }, app_file)
general.open_editor_file(app_file, 'app-pipe', 't2')
assert(vim.wait(1000, function()
	return vim.api.nvim_get_current_buf() == vim.fn.bufnr(app_file)
end, 10))
assert(vim.deep_equal(app, { 'herdr-app do nvim-aware.editor_enter:t2:t1' }), vim.inspect(app))
vim.cmd.quit()
assert(
	vim.deep_equal(app, {
		'herdr-app do nvim-aware.editor_enter:t2:t1',
		'herdr-app do nvim-aware.editor_leave:t2:t1',
	}),
	vim.inspect(app)
)
-- ai.focus.after_edit off: Neovim keeps focus, the agent's pane is left as it is.
local koala = require('KoalaVim')
local conf = koala.conf
koala.conf = { ai = { focus = { after_edit = false } } }
app = {}
general.open_editor_file(app_file, 'stay-pipe', 't2')
assert(vim.wait(1000, function()
	return vim.api.nvim_get_current_buf() == vim.fn.bufnr(app_file)
end, 10))
vim.cmd.quit()
assert(vim.deep_equal(app, { 'herdr-app do nvim-aware.editor_enter:t2:t1' }), vim.inspect(app))
koala.conf = conf
-- A tool in a Neovim terminal inherits Neovim's terminal id: edited in place, no app calls.
app = {}
general.open_editor_file(app_file, 'self-pipe', 't1')
assert(vim.wait(1000, function()
	return vim.api.nvim_get_current_buf() == vim.fn.bufnr(app_file)
end, 10))
vim.cmd.quit()
assert(#app == 0, vim.inspect(app))
vim.system = system
vim.fn.delete(app_file)
print('herdr-app: the mod takes the editor round-trip; a Neovim-terminal tool edits in place')
