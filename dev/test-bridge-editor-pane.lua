-- A pane editor (`ai.mux.editor`) edits a scratch file of its own. A second `editor.open` for the agent while
-- that pane is open (the person pressed Ctrl-G again, or a late Ctrl-G arrived) must hand the pane the agent's
-- current text instead of refocusing the text it was opened with; an edit saved in the pane is kept.
--
--   nvim --headless -u NONE -l dev/test-bridge-editor-pane.lua      (no bridge needed: the client calls are recorded)
vim.opt.rtp:prepend(vim.fn.getcwd())
package.loaded['KoalaVim'] = { conf = { ai = { mux = { editor = 'pane-down' } } } }
vim.env.HC_TERMINAL_ID = 'host'
vim.env.HC_TERMINAL_SOCKET = '/tmp/koala-test-hc.sock'
vim.env.HERDR_PANE_ID = nil
local AGENT = 'app:t2@/tmp/koala-test-hc.sock'

local opened = {}
package.loaded['KoalaVim.utils.ai.general'] = {
	open_pane_editor = function(file, pipe, caller, on_close)
		table.insert(opened, { file = file, pipe = pipe, caller = caller, on_close = on_close })
		return true
	end,
}
local bridge = require('KoalaVim.utils.ai.bridge')
local calls = {}
bridge.claim = function(agent) table.insert(calls, { 'claim', agent }) end
bridge.release = function(agent) table.insert(calls, { 'release', agent }) end
bridge.draft_put = function(agent, text, base, force, cb)
	table.insert(calls, { 'put', agent, text, force })
	cb({ ok = true, result = { rev = base + 1 } })
end
bridge.fill = function(agent, text, cb)
	table.insert(calls, { 'fill', agent, text })
	cb({ ok = true })
end
local editor = require('KoalaVim.utils.ai.bridge_editor')

local function read(file)
	return table.concat(vim.fn.readfile(file, 'b'), '\n')
end

-- the first Ctrl-G: a pane for the box's text
editor.on_editor_open(AGENT, { text = 'old box', rev = 1 })
assert(#opened == 1 and opened[1].caller == 't2', vim.inspect(opened))
local scratch = opened[1].file
assert(read(scratch) == 'old box')

-- the box changed meanwhile and the person presses Ctrl-G again: still one pane, now with the box's text
editor.on_editor_open(AGENT, { text = 'fresh box', rev = 2 })
assert(#opened == 1, 'a second pane was opened')
assert(read(scratch) == 'fresh box', 'the pane keeps the stale text: ' .. read(scratch))
assert(editor.edit_of(AGENT).opened == 'fresh box' and editor.edit_of(AGENT).rev == 2)

-- an unchanged box leaves the file alone
editor.on_editor_open(AGENT, { text = 'fresh box', rev = 2 })
assert(read(scratch) == 'fresh box')

-- a closed pane without a change sends nothing
local edit = editor.edit_of(AGENT)
opened[1].on_close()
assert(editor.edit_of(AGENT) == nil)
assert(not vim.tbl_contains(vim.tbl_map(function(c) return c[1] end, calls), 'fill'), vim.inspect(calls))

-- an edit saved in the pane wins over a newer box text, and goes out on close
calls = {}
editor.on_editor_open(AGENT, { text = 'box 3', rev = 3 })
assert(#opened == 2)
local scratch2 = opened[2].file
vim.fn.writefile({ 'my edit' }, scratch2, 'b')
editor.on_editor_open(AGENT, { text = 'box 4', rev = 4 })
assert(read(scratch2) == 'my edit', 'a saved edit was overwritten')
opened[2].on_close()
local fill
for _, c in ipairs(calls) do
	if c[1] == 'fill' then
		fill = c
	end
end
assert(fill and fill[3] == 'my edit', vim.inspect(calls))

print('Bridge editor (pane): a second editor.open refreshes the open pane, a saved edit is kept passed')
vim.cmd('qa!')
