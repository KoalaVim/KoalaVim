-- Run from the repository root with: nvim --headless -u NONE -l dev/test-ai-focus.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local koala = { conf = { ai = {} } }
package.loaded['KoalaVim'] = koala
local sent = {}
package.loaded['sidekick.cli'] = {
	send = function(opts)
		sent[#sent + 1] = opts
	end,
	render = function()
		return '', nil
	end,
	prompt = function(cb)
		cb(nil, { { { 'hi' } } })
	end,
}
package.loaded['sidekick.cli.session'] = {
	attached = function()
		return { x = true } -- attached: with_default_tool sends straight away
	end,
}
local ai = require('KoalaVim.utils.ai.general')

-- Both default to focusing the agent, so existing setups keep their behavior.
assert(ai.focus_after_edit() and ai.focus_on_send())
koala.conf.ai.focus = { after_edit = false }
assert(not ai.focus_after_edit() and ai.focus_on_send())
koala.conf.ai.focus = { on_send = false, after_edit = vim.NIL }
assert(ai.focus_after_edit() and not ai.focus_on_send())

-- Sends carry ai.focus.on_send.
vim.api.nvim_buf_set_name(0, vim.fn.getcwd() .. '/README.md')
ai.send_context('file')
assert(#sent == 1 and sent[1].focus == false, vim.inspect(sent))
koala.conf.ai.focus = {}
ai.send_context('file')
assert(#sent == 2 and sent[2].focus == true, vim.inspect(sent))
print('ai.focus.after_edit and ai.focus.on_send control focusing the agent')
