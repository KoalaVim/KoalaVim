local api = vim.api

local koala_early_autocmds = api.nvim_create_augroup('koala_early', { clear = true })

api.nvim_create_autocmd('FileType', {
	group = koala_early_autocmds,
	pattern = { 'log' },
	callback = function()
		-- Disable search wrapping for log files
		vim.opt_local.wrapscan = false
	end,
})

api.nvim_create_autocmd('BufUnload', {
	group = koala_early_autocmds,
	callback = function(args)
		if vim.bo[args.buf].filetype ~= 'sidekick_terminal' then
			return
		end
		vim.schedule(function()
			require('KoalaVim.utils.windows').quit_if_nothing_left(args.buf)
		end)
	end,
})

vim.filetype.add({
	extension = {
		mdc = 'markdown',
		tmux = 'tmux',
		tofu = 'terraform',
		tpl = 'helm',
	},
	pattern = {
		['.*/templates/.*%.yaml'] = 'helm',
		['.*/templates/.*%.yml'] = 'helm',
	},
})
