-- Run from the repository root with: nvim --headless -u NONE -l dev/test-herdr-app-status.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.env.HC_TERMINAL_ID = 't1'
local executable = vim.fn.executable
vim.fn.executable = function(name)
	return name == 'hc' and 1 or executable(name)
end
local labels = {}
vim.system = function(cmd)
	labels[#labels + 1] = table.concat(cmd, ' ')
	return {
		wait = function()
			return { code = 0 }
		end,
	}
end
local diffs = {}
package.loaded['codediff.ui.lifecycle.session'] = {
	get_active_diffs = function()
		return diffs
	end,
}
local function review(total, viewed)
	return {
		explorer = {
			review_ctx = {},
			tree = {
				get_nodes = function()
					return { { data = { review = { total = total, viewed = viewed } } } }
				end,
			},
		},
	}
end
local sent = {}
vim.api.nvim_ui_send = function(data)
	sent[#sent + 1] = data
end

local status = require('KoalaVim.utils.herdr_app_status')
status.setup()

-- Review progress sums every open review; an unchanged count isn't sent again.
diffs = { review(5, 2), review(3, 3) }
vim.api.nvim_exec_autocmds('User', { pattern = 'CodeDiffViewedChange' })
assert(vim.wait(500, function()
	return #labels == 1
end, 10))
assert(labels[1] == 'hc label t1 codediff.left=3 codediff.total=8', labels[1])
vim.api.nvim_exec_autocmds('User', { pattern = 'CodeDiffViewedChange' })
vim.wait(50, function()
	return false
end)
assert(#labels == 1, vim.inspect(labels))
-- Closing the last review clears the labels.
diffs = {}
vim.api.nvim_exec_autocmds('User', { pattern = 'CodeDiffClose' })
assert(vim.wait(500, function()
	return #labels == 2
end, 10))
assert(labels[2] == 'hc label t1 codediff.left= codediff.total=', labels[2])
print('codediff review progress is reported as herdr-core terminal labels')

-- The title of the agent's terminal (the one that reported OSC 7501) reaches the
-- outer terminal even when another buffer is focused.
vim.cmd.terminal('sleep 10')
local agent = vim.api.nvim_get_current_buf()
vim.b[agent].term_title = 'Fix the login bug'
vim.b[agent].herdr_7501 = true
vim.cmd.enew()
assert(vim.wait(2000, function()
	return #sent > 0
end, 50))
assert(sent[#sent] == '\27]2;Fix the login bug\27\\', vim.inspect(sent))
print("the agent terminal's title is forwarded to herdr-app")
vim.cmd('silent! bwipeout! ' .. agent)
