local M = {}

local function is_entry_not_cword(entry, ctx)
	local word = entry:get_word()
	return word ~= string.sub(ctx.cursor_before_line, -#word, ctx.cursor.col - 1)
end

local function all_visible_buffers_source(priority, max_item_count)
	return {
		name = 'fuzzy_buffer',
		priority = priority,
		option = {
			fuzzy_backend = 'fzy',
			get_bufnrs = function()
				local bufs = {}
				for _, win in ipairs(vim.api.nvim_list_wins()) do
					if vim.api.nvim_win_get_config(win).relative == '' then
						bufs[vim.api.nvim_win_get_buf(win)] = true
					end
				end
				return vim.tbl_keys(bufs)
			end,
		},
		max_item_count = max_item_count,
		-- entry_filter = is_entry_not_cword,
	}
end

local function herdr_source(priority, max_item_count)
	return {
		name = 'fuzzy_herdr',
		priority = priority and priority - 50 or nil,
		max_item_count = max_item_count,
	}
end

-- Auto complete engine
table.insert(M, {
	'hrsh7th/nvim-cmp',
	version = false, -- last release is way too old
	event = { 'InsertEnter', 'CmdLineEnter' },
	dependencies = {
		'hrsh7th/cmp-nvim-lsp',
		'KoalaVim/cmp-fuzzy-buffer',
		'KoalaVim/cmp-fuzzy-path',
		'hrsh7th/cmp-cmdline',
		'dcampos/nvim-snippy',
		'dcampos/cmp-snippy',
		'ofirgall/cmp-lspkind-priority',
		'onsails/lspkind.nvim',
		'windwp/nvim-autopairs',
		'KoalaVim/cmp-fuzzy-dictionary',
		'KoalaVim/cmp-agents-skills',
		'hrsh7th/cmp-calc',
		'not-manu/filemention.nvim',
	},
	config = function(_, opts)
		-- onsails/lspkind-nvim
		local lspkind = require('lspkind')

		-- ofirgall/cmp-lspkind-priority
		local compare = require('cmp.config.compare')
		local lspkind_priority = require('cmp-lspkind-priority')
		lspkind_priority.setup({
			priority = {
				'Module',
				'Variable',
				'Field',
				'Keyword',
				'Snippet',

				'Method',
				'Function',
				'Constructor',
				'Class',
				'Interface',
				'Property',
				'Unit',
				'Value',
				'Enum',
				'Color',
				'File',
				'Reference',
				'Folder',
				'EnumMember',
				'Constant',
				'Struct',
				'Event',
				'Operator',
				'TypeParameter',
				'Text',
			},
		})

		local snippy = require('snippy')
		local cmp = require('cmp')
		cmp.setup({
			snippet = {
				expand = function(args)
					require('snippy').expand_snippet(args.body) -- For `snippy` users.
				end,
			},
			mapping = {
				['<C-u>'] = cmp.mapping(cmp.mapping.scroll_docs(-8), { 'i', 'c' }),
				['<C-d>'] = cmp.mapping(cmp.mapping.scroll_docs(8), { 'i', 'c' }),
				['<C-y>'] = cmp.mapping(cmp.mapping.scroll_docs(-1), { 'i', 'c' }),
				['<C-e>'] = cmp.mapping(cmp.mapping.scroll_docs(1), { 'i', 'c' }),
				['<C-Space>'] = cmp.mapping(cmp.mapping.complete(), { 'i', 'c' }),
				['<C-n>'] = cmp.mapping(cmp.mapping.select_next_item(), { 'i', 'c' }),
				['<C-p>'] = cmp.mapping(cmp.mapping.select_prev_item(), { 'i', 'c' }),
				['<CR>'] = cmp.mapping(function(fallback)
					if cmp.visible() and cmp.get_selected_entry() ~= nil then
						cmp.confirm({ select = true, behavior = cmp.ConfirmBehavior.Insert })
					else
						fallback()
					end
				end, { 'i' }),
				-- ['<Esc>'] = cmp.mapping(function (fallback)
				-- 	-- if cmp.visible() and snippy.can_jump(1) then
				-- 	if snippy.can_jump(1) then
				-- 		snippy.next()
				-- 	end
				-- 	fallback()
				-- end, { 'i' }),
				['<Tab>'] = cmp.mapping(function(fallback)
					if cmp.visible() then
						cmp.select_next_item()
					elseif snippy.can_jump(1) then
						snippy.next()
					else
						fallback()
					end
				end, { 'i', 'c' }),
				['<S-Tab>'] = cmp.mapping(function(fallback)
					if cmp.visible() then
						cmp.select_prev_item()
					elseif snippy.can_jump(-1) then
						snippy.previous()
					else
						fallback()
					end
				end, { 'i', 'c' }),
			},
			formatting = {
				format = lspkind.cmp_format({
					symbol_map = require('ofirkai.plugins.nvim-cmp').kind_icons,
					maxwidth = 50,
					mode = 'symbol',
				}),
			},
			window = require('ofirkai.plugins.nvim-cmp').window,
			sources = cmp.config.sources({
				{
					-- source for layzdev.nvim require statements and module annotations
					name = 'lazydev',
					group_index = 0, -- set group index to 0 to skip loading LuaLS completions
				},
				{
					name = 'nvim_lsp',
					priority = 1000,
					max_item_count = opts.lsp_max_item_count or 10,
					entry_filter = function(entry, ctx)
						-- Don't try to complete keywords or text when the user already typed the content
						local type = require('cmp.types').lsp.CompletionItemKind[entry:get_kind()]
						if type == 'Keyword' or type == 'Text' then
							return is_entry_not_cword(entry, ctx)
						end

						return true
					end,
				},
				{ name = 'filemention', priority = 600 },
				{ name = 'fuzzy_path', option = { trailing_slash = true, fuzzy_backend = 'zf' }, priority = 500 },
				{ name = 'agents_skills', priority = 300, option = { fuzzy_backend = 'fzf' } },
				{ name = 'snippy', priority = 200 },
				all_visible_buffers_source(150, 10),
				herdr_source(150, 10),
				{
					name = 'fuzzy_dictionary',
					priority = 50,
					max_item_count = 7,
					keyword_length = 2,
				},
				{ name = 'calc', priority = 50 },
			}),
			-- performance = {
			-- 	debounce = 30, -- default: 60
			-- 	throttle = 15, -- default: 30
			-- },
			sorting = {
				comparators = {
					lspkind_priority.compare, -- compare.kind,
					require('cmp_fuzzy_buffer.compare'),
					require('cmp_fuzzy_herdr.compare'),
					compare.offset,
					compare.exact,
					-- compare.scopes,
					compare.score,
					compare.recently_used,
					compare.locality,
					compare.sort_text,
					compare.length,
					compare.order,
				},
			},
			preselect = cmp.PreselectMode.None, -- Auto select the first item
			experimental = {
				ghost_text = require('KoalaVim').conf.autocomplete.ghost_text and { hl_group = 'CmpGhostText' } or false,
			},
		})
		cmp.setup.cmdline('/', {
			sources = {
				all_visible_buffers_source(nil, 15),
				herdr_source(nil, 15),
			},
		})

		cmp.setup.cmdline(':', {
			sources = cmp.config.sources({
				{ name = 'fuzzy_path', option = { trailing_slash = true, fuzzy_backend = 'zf' } },
			}, {
				{
					name = 'cmdline',
					option = {
						ignore_cmds = { 'Man', '!' },
					},
				},
			}),
		})

		-- ray-x/navigator.lua, No filetypes for guihua
		cmp.setup.filetype('guihua', {})
		cmp.setup.filetype('guihua_rust', {})

		local on_confirm_done_callback = function()
			require('nvim-autopairs.completion.cmp').on_confirm_done({ map_char = { tex = '' } })
		end

		cmp.event:on('confirm_done', on_confirm_done_callback)
	end,
})

-- Lazy load cmp_nvim_lsp for capabilities
table.insert(M, { 'hrsh7th/cmp-nvim-lsp', lazy = true })

-- Shared dependency for cmp-fuzzy-buffer, cmp-fuzzy-path, and cmp-fuzzy-dictionary
table.insert(M, {
	'KoalaVim/fuzzy.nvim',
	lazy = true,
	dependencies = {
		{ 'romgrk/fzy-lua-native', build = 'make' },
		{ 'nvim-telescope/telescope-fzf-native.nvim', build = 'make' },
		{ 'natecraddock/telescope-zf-native.nvim' },
	},
})

-- Fuzzy matching cmp source for buffer words
table.insert(M, {
	'KoalaVim/cmp-fuzzy-buffer',
	dependencies = { 'KoalaVim/fuzzy.nvim', 'KoalaVim/cmp-fuzzy-herdr' },
	lazy = true,
})

table.insert(M, { 'KoalaVim/cmp-fuzzy-herdr', dependencies = { 'KoalaVim/fuzzy.nvim' }, lazy = true })

-- Fuzzy matching cmp source for filesystem paths
table.insert(M, { 'KoalaVim/cmp-fuzzy-path', dependencies = { 'KoalaVim/fuzzy.nvim' }, lazy = true })

-- Fuzzy dictionary cmp source
table.insert(M, {
	'KoalaVim/cmp-fuzzy-dictionary',
	lazy = true,
	dependencies = { 'KoalaVim/fuzzy.nvim' },
	config = function()
		require('cmp_fuzzy_dictionary').reload({
			paths = { '/usr/share/dict/words' },
			fuzzy_backend = 'fzf',
		})
	end,
})

-- Agent skills cmp source
table.insert(M, {
	'KoalaVim/cmp-agents-skills',
	lazy = true,
	dependencies = { 'KoalaVim/fuzzy.nvim' },
})

-- Mention and complete file paths in insert mode
table.insert(M, {
	'not-manu/filemention.nvim',
	event = 'InsertEnter',
	dependencies = { 'dmtrKovalenko/fff.nvim' },
	opts = {
		filetypes = { 'markdown', 'text', 'gitcommit', 'sidekick_koala_prompt' },
		finder = 'fff',
	},
})

-- Github cmp source
table.insert(M, {
	'petertriho/cmp-git',
	ft = 'gitcommit',
	dependencies = {
		'hrsh7th/nvim-cmp',
	},
	config = function()
		require('cmp_git').setup()

		require('cmp').setup.filetype('dap-repl', {
			sources = {
				{ name = 'dap' },
			},
		})

		require('cmp').setup.filetype('dapui_watches', {
			sources = {
				all_visible_buffers_source(150, 15),
				herdr_source(150, 15),
				{ name = 'dap' },
			},
		})
	end,
})

-- Snippet engine (TextMate/UltiSnips-compatible, integrates with nvim-cmp)
table.insert(M, {
	'dcampos/nvim-snippy',
	dependencies = {
		'ofirgall/vim-snippets',
	},
	event = 'InsertEnter',
	opts = {
		mappings = {
			s = {
				['<Tab>'] = 'next',
				['<S-Tab>'] = 'previous',
			},
			nx = {
				['<Tab>'] = 'next',
				['<S-Tab>'] = 'previous',
			},
		},
	},
})

-- Auto-insert matching pairs (brackets, quotes) with treesitter awareness
table.insert(M, {
	'windwp/nvim-autopairs',
	event = 'InsertEnter',
	opts = {
		check_ts = true,
		disable_filetype = { 'snacks_picker_input', 'guihua', 'guihua_rust', 'clap_input' },
	},
})

-- Cargo.toml completion, version info, and management for Rust crates
table.insert(M, {
	'saecki/crates.nvim',
	ft = 'toml',
	dependencies = {
		'hrsh7th/nvim-cmp',
	},
	config = function()
		require('crates').setup()

		require('cmp').setup.filetype('toml', {
			sources = {
				{ name = 'crates', priority = 500 },
				all_visible_buffers_source(nil, 15),
				herdr_source(nil, 15),
			},
		})
	end,
})

return M
