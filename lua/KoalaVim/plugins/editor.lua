local M = {}
-- Misc editor plugins
local api = vim.api

local usercmd = require('KoalaVim.utils.cmd')

-- Auto-save files on leaving insert/changes (skips hex buffers, insert mode)
table.insert(M, {
	'ofirgall/AutoSave.nvim', -- fork
	event = 'VeryLazy',
	opts = {
		clean_command_line_interval = 1000,
		on_off_commands = true,
		execution_message = '',
	},
	config = function(_, opts)
		local autosave = require('autosave')
		autosave.setup(opts)

		autosave.hook_before_actual_saving = function()
			---@diagnostic disable-next-line: undefined-field
			-- Ignore RaafatTurki/hex.nvim
			if vim.b.hex then
				vim.g.auto_save_abort = true
				return
			end

			local mode = vim.api.nvim_get_mode()
			-- Don't save while we in insert/select mode (triggered with autopair and such)
			if mode.mode ~= 'n' then
				vim.g.auto_save_abort = true
				return
			end
		end
	end,
})

-- Auto-detect indentation style (tabs vs spaces, width) per file
table.insert(M, {
	'KoalaVim/guess-indent.nvim', -- fork
	priority = 200, -- Load before auto-session
	opts = {
		post_guess_hook = function(is_tabs)
			---@diagnostic disable-next-line: inject-field
			vim.b.Koala_tabs = is_tabs
			if is_tabs then
				vim.opt_local.listchars:append('lead:⋅')
			else
				vim.opt_local.listchars:append('lead: ')
			end
			local tab_size = require('KoalaVim').conf.editor.indent.tab_size
			local n = math.max(tab_size.min, math.min(vim.bo[0].tabstop, tab_size.max))
			vim.bo[0].tabstop = n
		end,
	},
	config = function(_, opts)
		local conf = require('KoalaVim').conf.editor.indent

		-- Override default editorconfig indent size handler by one that cap the tab size to 4
		---@diagnostic disable-next-line: duplicate-set-field
		require('editorconfig').properties.indent_size = function(bufnr, val, ec_opts)
			if val == 'tab' then
				vim.bo[bufnr].shiftwidth = 0
				vim.bo[bufnr].softtabstop = 0
			else
				local n = assert(tonumber(val), 'indent_size must be a number')
				n = math.max(conf.tab_size.min, math.min(n, conf.tab_size.max))

				vim.bo[bufnr].shiftwidth = n
				vim.bo[bufnr].softtabstop = -1
				if not ec_opts.tab_width then
					vim.bo[bufnr].tabstop = n
				end
			end
		end

		require('guess-indent').setup(opts)
	end,
})

local floating_code_ns = api.nvim_create_namespace('Floating Window for Code')
api.nvim_set_hl(floating_code_ns, 'NormalFloat', { link = 'Normal' })

-- Zoom the current split into a full-screen floating window
table.insert(M, {
	'ofirgall/NeoZoom.lua', -- fork
	opts = {
		winopts = {
			offset = {
				top = 0.02,
				width = 1.0,
				height = 0.98,
			},
			border = '',
		},
		callbacks = {
			function()
				api.nvim_set_hl_ns(floating_code_ns)
				require('lualine').hide({ place = { 'winbar' } })
				-- vim.o.laststatus = 0
				vim.wo.winbar = ''
				-- vim.o.showtabline = 0
			end,
		},
		close_callbacks = {
			function()
				-- vim.o.laststatus = 3
				-- vim.o.showtabline= 2
				require('lualine').hide({ place = { 'winbar' }, unhide = true })
			end,
		},
	},
	config = function(_, opts)
		require('neo-zoom').setup(opts)

		-- Protect UnZoom when accidentally trying to leave the zoomed window
		-- unless it's a floating window e.g: fff picker
		vim.api.nvim_create_autocmd('WinLeave', {
			group = vim.api.nvim_create_augroup('NeoZoomAutoClose', { clear = true }),
			callback = function()
				local neo_zoom = require('neo-zoom')
				if not neo_zoom.is_neo_zoom_float() then
					return
				end
				vim.schedule(function()
					-- Don't unzoom if we entered a floating window (e.g. NeoGit)
					local win_config = vim.api.nvim_win_get_config(0)
					if win_config.relative ~= '' then
						return
					end
					-- Only unzoom if the zoom is still active (not already closed by NeoZoomToggle)
					if neo_zoom.did_zoom()[1] then
						vim.cmd('NeoZoomToggle')
					end
				end)
			end,
		})
	end,
	cmd = 'NeoZoomToggle',
	keys = {
		{
			'<M-z>',
			function()
				local host = require('KoalaVim.utils.ai.host')
				-- herdr-app: Alt-z zooms the pane you're in, this Neovim's (the agent's
				-- pane zooms with its own Alt-z)
				if host.kind() == 'herdr_app' and require('KoalaVim.utils.ai.general').zoom_self() then
					return
				end
				if host.kind() and require('KoalaVim.utils.ai.general').zoom_herdr() then
					return
				end
				vim.cmd('NeoZoomToggle')
			end,
			mode = { 'n', 'v', 't' },
			desc = 'Zoom split',
			nowait = true,
		},
	},
})

-- Highlight and navigate TODO/FIXME/HACK/NOTE comments
table.insert(M, {
	'folke/todo-comments.nvim',
	event = { 'BufReadPost', 'BufNewFile' },
	opts = {
		signs = false,
		highlight = {
			before = '',
			keyword = 'fg',
			after = '',
		},
		colors = {
			error = { 'DiagnosticError', 'ErrorMsg', '#DC2626' },
			warning = { '@text.danger', 'DiagnosticWarning', 'WarningMsg', '#FBBF24' },
			info = { '@text.warning', 'DiagnosticInfo', '#2563EB' },
			hint = { '@text.note', 'DiagnosticHint', '#10B981' },
			default = { '@text.note', '#7C3AED' },
		},
	},
	config = function(_, opts)
		require('todo-comments').setup(opts)
	end,
	keys = {
		{
			']t',
			function()
				require('todo-comments').jump_next()
			end,
			desc = 'Next todo comment',
		},
		{
			'[t',
			function()
				require('todo-comments').jump_prev()
			end,
			desc = 'Previous todo comment',
		},
	},
})

-- Highlight color codes (#RRGGBB, rgb(), named colors) inline
table.insert(M, {
	'KoalaVim/nvim-colorizer.lua',
	event = { 'BufReadPost', 'BufNewFile' },
	opts = {
		'*',
	},
	config = function(_, opts)
		require('colorizer').setup(opts)
	end,
})

-- Scope buffers to their tab (tab-local buffer lists)
table.insert(M, {
	'tiagovla/scope.nvim',
	opts = {},
	config = function(_, opts)
		require('scope').setup(opts)
	end,
})

local femaco_margin = {
	width = 10,
	height = 6,
	top = 2,
}
-- Edit markdown code fences in a floating window with proper LSP/formatting
table.insert(M, {
	'gen4438/nvim-FeMaco.lua',
	cmd = 'FeMaco',
	keys = {
		{
			'<leader>e',
			function()
				require('femaco.edit').edit_code_block()
			end,
			'Edit markdown codeblocks',
		},
	},
	opts = {
		post_open_float = function(winnr)
			api.nvim_win_set_hl_ns(winnr, floating_code_ns)
		end,
		float_opts = function(_)
			local width = math.floor(vim.o.columns * 0.65)
			local height = math.floor(vim.o.lines * 0.6)
			local row = math.floor((vim.o.lines - height) / 2)
			local col = math.floor((vim.o.columns - width) / 2)

			return {
				relative = 'editor',
				width = width,
				height = height,
				col = col,
				row = row,
				border = 'rounded',
				zindex = 1,
			}
		end,
		ensure_newline = function(_)
			return true
		end,
	},
	config = function(_, opts)
		require('femaco').setup(opts)
	end,
})

-- Open URL/file/issue-ref under the cursor in the right external app
table.insert(M, {
	'ofirgall/open.nvim',
	lazy = true,
	keys = {
		{
			'<leader>gx',
			function()
				require('open').open_cword()
			end,
			desc = 'Open current word',
		},
	},
	opts = {
		openers_config = {
			-- TODO: move to personal
			['markdown-preview'] = {
				system_open = {
					cmd = 'gh',
					args = { 'markdown-preview', '--full' },
				},
			},
		},
	},
	config = function(_, opts)
		require('open').setup(opts)

		-- TODO: move to personal
		require('open').register_opener({
			name = 'markdown-preview',
			open_fn = function(text)
				if text:match('%.md$') then
					return { text }
				end
			end,
		})
	end,
	dependencies = {
		{
			'ofirgall/open-jira.nvim',
			config = function(_, opts)
				-- Verify open-jira options
				if not opts.url then
					local koala_opts = require('KoalaVim').conf.plugins.open_jira
					if not require('KoalaVim.conf').verify(koala_opts) then
						return
					end
					opts.url = koala_opts.jira_url
				end

				require('open-jira').setup(opts)
			end,
		},
	},
})

-- Highlight and trim trailing whitespace/blank lines at end of file
table.insert(M, {
	'zakharykaplan/nvim-retrail',
	event = { 'BufReadPost', 'BufNewFile' },
	cmd = 'TrimWhiteSpace',
	opts = {
		hlgroup = 'NvimInternalError',
		filetype = {
			exclude = {
				'diff',
				'git',
				'gitcommit',
				'unite',
				'qf',
				'help',
				'markdown',
				'fugitive',
				'toggleterm',
				'log',
				'noice',
				'nui',
				'notify',
				'floggraph',
				'chatgpt',
			},
		},
		trim = {
			auto = false,
			whitespace = true, -- Trailing whitespace as highlighted.
			blanklines = true, -- Final blank (i.e. whitespace only) lines.
		},
	},
	config = function(_, opts)
		-- Overriding neovim's default whitespace trim autocmd, clashes with autosave
		---@diagnostic disable-next-line: duplicate-set-field
		require('editorconfig').properties.trim_trailing_whitespace = function() end

		local retrail = require('retrail')
		retrail.setup(opts)
		usercmd.create('TrimWhiteSpace', 'Remove line ending whitespace', function()
			retrail:trim()
		end, {})
	end,
})

-- Unified window navigation between Neovim splits and tmux/wezterm/zellij/herdr panes
table.insert(M, {
	'numToStr/Navigator.nvim',
	lazy = vim.env.HERDR_PANE_ID == nil or vim.env.HERDR_PANE_ID == '',
	opts = {
		disable_on_zoom = false,
	},
	config = function(_, opts)
		-- Herdr: checked first because herdr sets HERDR_PANE_ID and may run inside
		-- a terminal that also has $TMUX from an outer session.
		if vim.env.HERDR_PANE_ID ~= nil and vim.env.HERDR_PANE_ID ~= '' then
			local ok, herdr = pcall(function()
				return require('KoalaVim.utils.plugins.navigator_herdr'):new()
			end)
			opts.mux = ok and herdr or 'auto'
		-- Herdr desktop app: its terminals run in herdr-core, which sets HC_TERMINAL_ID.
		elseif vim.env.HC_TERMINAL_ID ~= nil and vim.env.HC_TERMINAL_ID ~= '' then
			local ok, herdr_app = pcall(function()
				return require('KoalaVim.utils.plugins.navigator_herdr_app'):new()
			end)
			opts.mux = ok and herdr_app or 'auto'
		-- Navigator ships no zellij backend. Checked before 'auto' detection because
		-- zellij nested inside wezterm sets both $ZELLIJ and TERM_PROGRAM=WezTerm,
		-- and the innermost multiplexer owns the pane we live in.
		elseif vim.env.ZELLIJ ~= nil then
			local ok, zellij = pcall(function()
				return require('KoalaVim.utils.plugins.navigator_zellij'):new()
			end)
			opts.mux = ok and zellij or 'auto'
		end

		require('Navigator').setup(opts)
	end,
	cmd = { 'NavigatorLeft', 'NavigatorRight', 'NavigatorDown', 'NavigatorUp' },
	keys = {
		{ '<C-h>', '<cmd>NavigatorLeft<cr>', mode = { 'n', 't' }, desc = 'Navigate left' },
		{ '<C-j>', '<cmd>NavigatorDown<cr>', mode = { 'n', 't' }, desc = 'Navigate down' },
		{ '<C-k>', '<cmd>NavigatorUp<cr>', mode = { 'n', 't' }, desc = 'Navigate up' },
		{ '<C-l>', '<cmd>NavigatorRight<cr>', mode = { 'n', 't' }, desc = 'Navigate right' },
	},
})

-- Herdr desktop app (herdr-core terminals set HC_TERMINAL_ID): agents in a :terminal
-- report their status with OSC 7501, which Neovim swallows; herdr-nvim-nav forwards
-- it. Also reports codediff review progress and the agent's title to the app.
-- Pane navigation stays with Navigator.nvim.
table.insert(M, {
	'ofirgall/herdr-nvim-nav',
	cond = vim.env.HC_TERMINAL_ID ~= nil and vim.env.HC_TERMINAL_ID ~= '',
	lazy = false,
	config = function()
		require('herdr-nvim-nav.status_forward').setup()
		require('KoalaVim.utils.herdr_app_status').setup()
	end,
})

-- Toggle current buffer between text and hexdump view
table.insert(M, {
	'RaafatTurki/hex.nvim',
	cmd = { 'HexDump', 'HexAssemble', 'HexToggle' },
	opts = {},
	config = function(_, opts)
		require('hex').setup(opts)
	end,
})

-- Read/write files requiring sudo from inside Neovim
table.insert(M, {
	'lambdalisue/suda.vim',
	cmd = { 'SudaRead', 'SudaWrite' },
})

-- Edit quickfix, location list and registers as regular buffers
table.insert(M, {
	'rbong/vim-buffest',
	cmd = {
		'Regsplit',
		'Regvsplit',
		'Regtabedit',
		'Regedit',
		'Regpedit',
		'Qflistsplit',
		'Qflistvsplit',
		'Qflisttabedit',
		'Qflistedit',
		'Loclistsplit',
		'Loclistvsplit',
		'Loclisttabedit',
		'Loclistedit',
	},
})

-- Syntax highlighting for generic log files
table.insert(M, {
	'ofirgall/vim-log-highlighting',
	ft = 'log',
})

-- File operations inside Neovim (rename, trash, move, duplicate, chmod)
table.insert(M, {
	'ofirgall/nvim-genghis', -- fork
	cmd = {
		'NewFromSelection',
		'Duplicate',
		'Rename',
		'Trash',
		'Move',
		'CopyFilename',
		'CopyFilepath',
		'CopyRelativePath',
		'CopyDirectoryPath',
		'CopyRelativeDirectoryPath',
		'Chmodx',
		'New',
	},
	config = function()
		vim.g.genghis_use_systemclipboard = true
	end,
})

-- Flash-highlight regions affected by undo/redo operations
table.insert(M, {
	'tzachar/highlight-undo.nvim',
	keys = { 'u', '<C-r>' },
	config = function(_, opts)
		require('highlight-undo').setup(opts)
	end,
})

-- Multiple-replace UI — run several search/replaces together with preview
table.insert(M, {
	'AckslD/muren.nvim',
	cmd = {
		'MurenToggle',
		'MurenOpen',
		'MurenClose',
		'MurenFresh',
		'MurenUnique',
	},
	config = function(_, opts)
		require('muren').setup(opts)
	end,
})

-- Visual tree browser of the full undo history
table.insert(M, {
	'mbbill/undotree',
	cmd = 'UndotreeToggle',
	keys = {
		{
			'<leader>uu',
			'<cmd>UndotreeToggle<cr>',
			mode = 'n',
		},
	},
	config = function()
		vim.g.undotree_WindowLayout = 4
		vim.g.undotree_SplitWidth = 50
		vim.g.undotree_SetFocusWhenToggle = 1
		vim.g.undotree_DiffDisplayCommand = 'delta'
		vim.g.undotree_DiffpanelHeight = 20
	end,
})

-- Persistently highlight arbitrary words in multiple colors for tracking
table.insert(M, {
	'ofirgall/interestingwords.nvim', -- fork
	keys = {
		{ '<leader>m', desc = 'Mark (highlight) an interesting word (toggle)', mode = { 'n', 'x' } },
	},
	opts = {
		colors = { '#aeee00', '#ff0000', '#0000ff', '#b88823', '#ffa724', '#ff2c4b' },
		color_key = '<leader>m',
		search_count = false,
		navigation = false,
		search_key = nil,
		cancel_search_key = nil,
		cancel_color_key = nil,
	},
	config = function(_, opts)
		require('interestingwords').setup(opts)
	end,
})

-- Pretty panel for diagnostics, quickfix, loclist, references, todo comments
table.insert(M, {
	'ofirgall/trouble.nvim', -- fork
	lazy = true,
	dependencies = { 'nvim-tree/nvim-web-devicons' },
	cmd = { 'TroubleToggle', 'Trouble' },
	keys = {
		{ '<leader>t', '<cmd>TroubleToggle<cr>', desc = 'Toggle Trouble Panel' },
		{ '<leader>xx', '<cmd>TroubleToggle document_diagnostics<cr>', desc = 'Document Diagnostics (Trouble)' },
		{ '<leader>xX', '<cmd>TroubleToggle workspace_diagnostics<cr>', desc = 'Workspace Diagnostics (Trouble)' },
		{ '<leader>xl', '<cmd>TroubleToggle loclist<cr>', desc = 'Location List (Trouble)' },
		{ '<leader>xq', '<cmd>TroubleToggle quickfix<cr>', desc = 'Quickfix List (Trouble)' },
		{
			'[q',
			function()
				if require('trouble').is_open() then
					require('trouble').previous({ skip_groups = true, jump = true })
				else
					vim.cmd.cprev()
				end
			end,
			desc = 'Previous trouble/quickfix item',
		},
		{
			']q',
			function()
				if require('trouble').is_open() then
					require('trouble').next({ skip_groups = true, jump = true })
				else
					vim.cmd.cnext()
				end
			end,
			desc = 'Next trouble/quickfix item',
		},
	},
	opts = {
		use_diagnostic_signs = true,
	},
	config = function(_, opts)
		require('trouble').setup(opts)
	end,
})

-- Generate permalinks to the current line on the git host (GitHub/GitLab)
table.insert(M, {
	'linrongbin16/gitlinker.nvim',
	cmd = 'GitLink',
	config = function(_, opts)
		require('gitlinker').setup(opts)
	end,
})

-- Project-wide find and replace with live preview
table.insert(M, {
	'nvim-pack/nvim-spectre',
	lazy = true, -- Used by nvim-tree
	dependencies = {
		'nvim-lua/plenary.nvim',
	},
	cmd = 'FindAndReplace',
	keys = {
		{
			'<leader>fnr',
			function()
				require('spectre').toggle()
			end,
			desc = 'Toggle Find and Replace',
			mode = 'n',
		},
		{
			'<leader>fnc',
			function()
				require('spectre').open_visual({ select_word = true })
			end,
			desc = 'Find and replace current word',
			mode = 'n',
		},
		{
			'<leader>fn',
			'<esc><cmd>lua require("spectre").open_visual()<CR>',
			mode = 'x',
			desc = 'Find and replace selected text',
		},
	},
	config = function(_, opts)
		usercmd.create('FindAndReplace', 'Find and replace text', function()
			require('spectre').toggle(opts)
		end, {})

		HELPERS['spectre_panel'] = '?'
	end,
})

-- Dynamic scrolloff based on a fraction of the window height
table.insert(M, {
	'nkakouros-original/scrollofffraction.nvim',
	event = { 'BufEnter', 'WinEnter', 'WinNew', 'VimResized' },
	opts = {
		scrolloff_fraction = 0.1,
		scrolloff_absolute_filetypes = { 'qf' },
		scrolloff_absolute_value = 0,
	},
	config = function(_, opts)
		require('scrollofffraction').setup(opts)
	end,
})

-- Keep visual selection highlighted while in command-line mode (:)
table.insert(M, {
	'moyiz/command-and-cursor.nvim',
	event = 'VeryLazy',
	opts = {
		hl_group = 'Visual',
	},
	config = function(_, opts)
		require('command_and_cursor').setup(opts)
	end,
})

-- Repeat last ]x/[x bracket motion with ] / [
table.insert(M, {
	'ofirgall/bracket-repeat.nvim',
	priority = 99999999999, -- load last
	config = function(_, opts)
		require('bracket-repeat').setup(opts)
	end,
})

-- Visual sign column for Vim marks + better mark bindings
table.insert(M, {
	'ofirgall/marks.nvim', -- fork
	keys = { 'm' },
	opts = {},
	config = function(_, opts)
		require('marks').setup(opts)
	end,
})

-- folke QoL grab-bag: notifier, dim, scroll, input, picker, dashboard, etc.
table.insert(M, {
	'folke/snacks.nvim',
	priority = 1000,
	lazy = false,
	---@type snacks.Config
	opts = {
		-- your configuration comes here
		-- or leave it empty to use the default settings
		-- refer to the configuration section below
		bigfile = { enabled = false },
		dashboard = { enabled = false },
		explorer = { enabled = false },
		indent = { enabled = false },
		input = { enabled = false },
		picker = {
			enabled = true,
			ui_select = true,
			-- Redefine the built-in `default` preset instead of inlining a box list in
			-- `layout` below. snacks skips preset resolution entirely when `layout.layout`
			-- holds a box list, which would make every source's own preset (e.g. the
			-- compact, preview-less `select` used by vim.ui.select) a no-op.
			layouts = {
				default = {
					-- `reverse` lives here, not on `layout` below: a config-level `reverse`
					-- overrides every preset (M.layout merges the preset first, the config
					-- layout last), which forces bottom-up lists onto presets whose input
					-- sits on top and strands their results at the far edge.
					reverse = true,
					layout = {
						box = 'horizontal',
						width = 0.9,
						height = 0.9,
						{
							box = 'vertical',
							border = true,
							{ win = 'list', border = 'none' },
							{
								win = 'input',
								height = 1,
								border = 'top',
								title = '{title} {live} {flags}',
								title_pos = 'center',
							},
						},
						{ win = 'preview', title = '{preview}', border = true, width = 0.5 },
					},
				},
			},
			layout = {
				preset = 'default',
				-- Every preset except `default` ships `backdrop = false`. Set it here so
				-- the dimmed overlay applies whichever preset a source resolves to.
				layout = { backdrop = 60 },
			},
			win = {
				input = {
					keys = {
						['<C-j>'] = { 'list_down', mode = { 'i', 'n' } },
						['<C-k>'] = { 'list_up', mode = { 'i', 'n' } },
						['<C-x>'] = { 'edit_split', mode = { 'i', 'n' } },
						['<C-v>'] = { 'edit_vsplit', mode = { 'i', 'n' } },
						['<C-t>'] = { 'tab', mode = { 'i', 'n' } },
						['<C-s>'] = { 'toggle_preview', mode = { 'i', 'n' } },
						['<M-q>'] = { 'trouble_open', mode = { 'i', 'n' } },
					},
				},
				list = {
					keys = {
						['<C-j>'] = 'list_down',
						['<C-k>'] = 'list_up',
						['<C-x>'] = 'edit_split',
						['<C-s>'] = 'toggle_preview',
						['<M-q>'] = 'trouble_open',
					},
				},
			},
			sources = {
				select = {
					layout = { preset = 'select' },
				},
				notifications = {
					confirm = function(picker, item)
						picker:close()
						if item then
							vim.fn.setreg('+', item.text)
							vim.notify('Copied to clipboard', vim.log.levels.INFO)
						end
					end,
				},
			},
		},
		notifier = {
			timeout = 1800,
			enabled = true,
			style = 'fancy',
		},
		quickfile = { enabled = false },
		scope = { enabled = false },
		scroll = { enabled = false },
		statuscolumn = { enabled = false },
		words = { enabled = false },
		dim = {
			scope = {
				min_size = 2,
				max_size = 20,
				siblings = true,
			},
			-- animate scopes. Enabled by default for Neovim >= 0.10
			-- Works on older versions but has to trigger redraws during animation.
			---@type snacks.animate.Config|{enabled?: boolean}
			animate = {
				enabled = false,
			},
		},

		styles = {
			notification_history = {
				width = 0.8,
				height = 0.8,
				border = 'rounded',
			},
		},
	},
	keys = {
		{
			'<leader>n',
			function()
				if Snacks.config.picker and Snacks.config.picker.enabled then
					Snacks.picker.notifications()
				else
					Snacks.notifier.show_history()
				end
			end,
			desc = 'Notification History',
		},
		{
			'<leader>un',
			function()
				Snacks.notifier.hide()
			end,
			desc = 'Dismiss All Notifications',
		},
		{
			'<leader>ud',
			function()
				Snacks.toggle.get('dim'):toggle()
			end,
			desc = 'Toggle dim',
		},
	},
})

-- Browse and insert Nerd Font icons from a picker
table.insert(M, {
	'2kabhishek/nerdy.nvim',
	dependencies = {
		'folke/snacks.nvim',
	},
	cmd = 'Nerdy',
	opts = {
		max_recents = 30, -- Configure recent icons limit
		copy_to_clipboard = false, -- Copy glyph to clipboard instead of inserting
		copy_register = '+', -- Register to use for copying (if `copy_to_clipboard` is true)
	},
	keys = {
		{ '<leader>fi', '<cmd>Nerdy list<CR>', desc = 'Browse nerd icons' },
		{ '<leader>fI', '<cmd>Nerdy recents<CR>', desc = 'Browse recent nerd icons' },
	},
})

return M
