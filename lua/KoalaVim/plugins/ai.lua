local M = {}

local ai = require('KoalaVim.utils.ai.general')

local with_default_tool = ai.with_default_tool

-- AI CLI sidecar (Claude, Copilot, Cursor, etc.) integrated into Neovim
-- with NES inline next-edit suggestions and prompt send helpers.
table.insert(M, {
	'KoalaVim/sidekick.nvim', --fork
	config = function(_, opts)
		opts.cli.tools = opts.cli.tools or {}
		opts.cli.tools.cswap = require('KoalaVim.utils.ai.claude').cswap_tool()
		if require('KoalaVim').conf.ai.mux.split then
			opts.cli.mux = vim.tbl_extend('force', opts.cli.mux or {}, { enabled = true, create = 'split' })
		end
		require('sidekick').setup(opts)
		ai.setup_fast_typing_detection()
		ai.setup_auto_resize()
		require('KoalaVim.utils.ai.sessions').setup()
	end,
	opts = {
		cli = {
			---@class sidekick.win.Opts
			win = {
				split = {
					width = 0,
					height = 0,
				},
				keys = {
					-- Using Navigator.nvim to navigate
					nav_left = {
						'<c-h>',
						'<cmd>NavigatorLeft<cr>',
						expr = false,
						desc = 'navigate to the left window',
					},
					nav_down = {
						'<c-j>',
						'<cmd>NavigatorDown<cr>',
						expr = false,
						desc = 'navigate to the below window',
					},
					nav_up = {
						'<c-k>',
						'<cmd>NavigatorUp<cr>',
						expr = false,
						desc = 'navigate to the above window',
					},
					nav_right = {
						'<c-l>',
						'<cmd>NavigatorRight<cr>',
						expr = false,
						desc = 'navigate to the right window',
					},
				},
			},
			prompts = {
				changes = 'Review the branch changes',
				conflicts = 'Resolve conflicts, dont rebase --continue, dont push',
				ask_tool = ' ask via the ask question tool',
				sync_n_archive = '/openspec-sync-specs /openspec-archive-change and git commit',
				-- simple context prompts
				buffers = '{buffers}',
				file = '{file}',
				line = '{line}',
				position = '{position}',
				quickfix = '{quickfix}',
				selection = '{selection}',
				['function'] = '{function}',
				class = '{class}',
			},
			picker = 'fff', -- buffers fall back to snacks
			picker_opts = {
				files = { hidden = true, ignored = true }, -- show dotfiles and gitignored files
			},
			-- Small cursor-anchored prompt picker (like `ss`/`gs`)
			prompt_layout = function()
				local pos = vim.fn.screenpos(0, vim.fn.line('.'), vim.fn.col('.'))
				return {
					reverse = false,
					layout = {
						box = 'vertical',
						border = true,
						title = '{title}',
						title_pos = 'center',
						width = 80,
						height = 20,
						row = pos.row,
						col = pos.col,
						{ win = 'input', height = 1, border = 'bottom' },
						{ win = 'list', border = 'none' },
						{ win = 'preview', title = '{preview}', height = 0.5, border = 'top' },
					},
				}
			end,
		},
	},
	keys = {
		{
			'<C-e>',
			function()
				local states = require('sidekick.cli.state').get({ attached = true })
				local state = states[1]
				if state and require('KoalaVim.utils.ai.host').native_kind(state.session) then
					if not ai.focus_prompt_win() then
						ai.send_editor_key()
					end
					return
				end
				vim.cmd.normal({ vim.api.nvim_replace_termcodes('<C-e>', true, false, true), bang = true })
			end,
			desc = 'Edit attached agent prompt or scroll down',
			mode = 'n',
		},
		{
			'gf',
			function()
				require('KoalaVim.utils.editor').sidekick_goto_file(true)
			end,
			ft = 'sidekick_terminal',
			desc = 'Go to file + line number in editor split',
			mode = 'n',
		},
		{
			'gF',
			function()
				require('KoalaVim.utils.editor').sidekick_goto_file(false)
			end,
			ft = 'sidekick_terminal',
			desc = 'Go to file in editor split',
			mode = 'n',
		},
		{
			'<C-e>',
			function()
				ai.trigger_edit_prompt()
			end,
			ft = 'sidekick_terminal',
			desc = 'edit prompt via CLI native editor',
			mode = { 'n', 't' },
		},
		{
			'<C-M-e>',
			function()
				ai.trigger_edit_prompt({ layout = 'auto-split' })
			end,
			ft = 'sidekick_terminal',
			desc = 'edit prompt in a split of half the sidekick terminal',
			mode = { 'n', 't' },
		},
		{
			'<C-j>',
			function()
				if not ai.focus_prompt_win() then
					vim.cmd('NavigatorDown')
				end
			end,
			ft = 'sidekick_terminal',
			desc = 'focus edit prompt window',
			mode = { 'n', 't' },
		},
		{
			']p',
			function()
				ai.nav_to_prompt('n')
			end,
			ft = 'sidekick_terminal',
			desc = 'go to next prompt',
			mode = { 'n', 't' },
		},
		{
			'[p',
			function()
				ai.nav_to_prompt('N')
			end,
			ft = 'sidekick_terminal',
			desc = 'go to next prompt',
			mode = { 'n', 't' },
		},
		{
			'<M-r>',
			function()
				ai.toggle_max()
			end,
			ft = 'sidekick_terminal',
			desc = 'Toggle max/half size of sidekick terminal',
			mode = { 'n', 't' },
		},
		{
			'<M-z>',
			function()
				ai.zoom_sidekick()
			end,
			ft = 'sidekick_terminal',
			desc = 'Zoom sidekick terminal in a new tabpage',
			mode = { 'n', 't' },
		},
		{
			'<leader>uN',
			function()
				require('sidekick.nes').toggle()
			end,
			desc = 'Toggle sidekick NES',
		},
		{ '<leader>a', '', desc = '+ai', mode = { 'n', 'v' } },
		{
			'<c-.>',
			function()
				with_default_tool(require('sidekick.cli').toggle)
			end,
			desc = 'Sidekick Toggle',
			mode = { 'n', 't', 'i', 'x' },
		},
		{
			'<M-a>',
			function()
				with_default_tool(require('sidekick.cli').toggle)
			end,
			-- ft = 'sidekick_terminal',
			desc = 'Zoom sidekick terminal in a new tabpage',
			mode = { 'n', 't' },
		},
		{
			'<leader>ai',
			function()
				with_default_tool(require('sidekick.cli').show)
			end,
			desc = 'Open/Focus AI',
		},
		{
			'<leader>aa',
			function()
				with_default_tool(require('sidekick.cli').toggle)
			end,
			desc = 'Sidekick Toggle CLI',
		},
		{
			'<leader>as',
			function()
				require('KoalaVim.utils.ai.sessions').pick()
			end,
			desc = 'Select AI session (new as a cswap account, or attach to a herdr-app agent)',
		},
		{
			'<leader>ad',
			function()
				require('sidekick.cli').close()
			end,
			desc = 'Detach a CLI Session',
		},
		{
			'<leader>at',
			function()
				ai.send_context('this')
			end,
			mode = { 'x', 'n' },
			desc = 'Send This',
		},
		{
			'<M-a>',
			function()
				ai.send_context('this')
			end,
			mode = 'x',
			desc = 'Send This',
		},
		{
			'<M-A>',
			function()
				ai.send_context('file')
			end,
			desc = 'Send File',
		},
		{
			'<leader>af',
			function()
				ai.send_context('file')
			end,
			desc = 'Send File',
		},
		{
			'<leader>av',
			function()
				ai.send_context('selection')
			end,
			mode = { 'x' },
			desc = 'Send Visual Selection',
		},
		{
			'<leader>ap',
			function()
				require('sidekick.cli').prompt(function(_, text)
					if text then
						require('sidekick.cli').send({ text = text, focus = ai.focus_on_send() })
					end
				end)
			end,
			mode = { 'n', 'x' },
			desc = 'Sidekick Select Prompt',
		},
	},
})

return M
