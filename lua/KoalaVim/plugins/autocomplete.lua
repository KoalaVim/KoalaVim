local M = {}

-- LSP kinds, most relevant first. Items are sorted by kind before fuzzy score.
local KIND_PRIORITY = {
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
}

local function kind_rank_table()
	local kinds = require('blink.cmp.types').CompletionItemKind
	local rank = {}
	for i, name in ipairs(KIND_PRIORITY) do
		rank[kinds[name]] = i
	end
	return rank
end

-- Floating windows, not buffers, hold completion menus and pickers
local function visible_bufnrs()
	local bufs = {}
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		if vim.api.nvim_win_get_config(win).relative == '' then
			bufs[vim.api.nvim_win_get_buf(win)] = true
		end
	end
	return vim.tbl_keys(bufs)
end

-- Don't complete a keyword or text the user already typed
local function drop_typed_keywords(ctx, items)
	local kinds = require('blink.cmp.types').CompletionItemKind
	local before = ctx.line:sub(1, ctx.cursor[2])
	return vim.tbl_filter(function(item)
		if item.kind ~= kinds.Keyword and item.kind ~= kinds.Text then
			return true
		end
		local word = item.insertText or item.label
		return before:sub(-#word) ~= word
	end, items)
end

-- Plain words: without a kind blink would label them Property
local function as_text(_, items)
	local text = require('blink.cmp.types').CompletionItemKind.Text
	for _, item in ipairs(items) do
		item.kind = text
	end
	return items
end

local DISABLED_FILETYPES = { guihua = true, guihua_rust = true }

-- Dictionary words only help in prose; in code they are noise and cost a search per keystroke
local PROSE_FILETYPES = { 'markdown', 'text', 'norg', 'octo', 'sidekick_koala_prompt' }

local function prose_sources()
	local per_filetype = {}
	for _, ft in ipairs(PROSE_FILETYPES) do
		per_filetype[ft] = { inherit_defaults = true, 'fuzzy_dictionary' }
	end
	return per_filetype
end
-- Commands whose arguments are not completed in `:`
local IGNORED_CMDS = { Man = true }

-- Auto complete engine
table.insert(M, {
	'saghen/blink.cmp',
	version = '1.*', -- release tags ship the prebuilt Rust fuzzy matcher
	event = { 'InsertEnter', 'CmdlineEnter' },
	dependencies = {
		'saghen/blink.compat',
		'dcampos/nvim-snippy',
		'dcampos/cmp-snippy',
		'KoalaVim/cmp-fuzzy-herdr',
		'KoalaVim/cmp-fuzzy-dictionary',
		'KoalaVim/cmp-agents-skills',
		'hrsh7th/cmp-calc',
		'not-manu/filemention.nvim',
		'Kaiser-Yang/blink-cmp-git',
	},
	-- User opts are merged over these; `lsp_max_item_count` caps LSP items
	opts = function(_, opts)
		opts = vim.deepcopy(opts)
		local lsp_max_item_count = opts.lsp_max_item_count or 10
		opts.lsp_max_item_count = nil
		local snippy = require('snippy')
		local ofirkai_cmp = require('ofirkai.plugins.nvim-cmp')
		local kind_rank = kind_rank_table()

		local function compat(name, extra)
			return vim.tbl_extend('force', { name = name, module = 'blink.compat.source' }, extra or {})
		end

		local function in_search_cmdline()
			return vim.fn.getcmdtype() == '/' or vim.fn.getcmdtype() == '?'
		end

		local window = {
			border = ofirkai_cmp.design.border,
			winhighlight = ofirkai_cmp.design.winhighlight,
		}
		-- blink's max_height counts the border rows too
		local bordered = window.border ~= nil and window.border ~= 'none' and window.border ~= ''
		local menu_rows = require('KoalaVim').conf.autocomplete.menu_height + (bordered and 2 or 0)

		return vim.tbl_deep_extend('force', {
			enabled = function()
				return not DISABLED_FILETYPES[vim.bo.filetype]
					and (vim.bo.buftype ~= 'prompt' or vim.bo.filetype == 'dap-repl')
					and vim.b.completion ~= false
			end,
			keymap = {
				preset = 'none',
				['<C-Space>'] = { 'show', 'fallback' },
				['<C-n>'] = { 'select_next', 'fallback' },
				['<C-p>'] = { 'select_prev', 'fallback' },
				['<CR>'] = {
					-- Only confirm an item the user picked, otherwise a newline
					function(cmp)
						if cmp.get_selected_item() then
							return cmp.accept()
						end
					end,
					'fallback',
				},
				['<Tab>'] = { 'select_next', 'snippet_forward', 'fallback' },
				['<S-Tab>'] = { 'select_prev', 'snippet_backward', 'fallback' },
				['<C-u>'] = {
					function(cmp)
						return cmp.scroll_documentation_up(8)
					end,
					'fallback',
				},
				['<C-d>'] = {
					function(cmp)
						return cmp.scroll_documentation_down(8)
					end,
					'fallback',
				},
				['<C-y>'] = {
					function(cmp)
						return cmp.scroll_documentation_up(1)
					end,
					'fallback',
				},
				['<C-e>'] = {
					function(cmp)
						return cmp.scroll_documentation_down(1)
					end,
					'fallback',
				},
			},
			snippets = {
				expand = function(body)
					snippy.expand_snippet(body)
				end,
				active = function(filter)
					if filter and filter.direction then
						return snippy.can_jump(filter.direction)
					end
					return snippy.is_active()
				end,
				jump = function(direction)
					if direction > 0 then
						snippy.next()
					else
						snippy.previous()
					end
				end,
			},
			appearance = {
				-- Fall back to ofirkai's Cmp* highlights
				use_nvim_cmp_as_default = true,
				-- blink's icons, with any the user set in `autocomplete.kind_icons`
				kind_icons = require('KoalaVim').conf.autocomplete.kind_icons,
			},
			completion = {
				list = {
					max_items = 100,
					selection = { preselect = false, auto_insert = true },
				},
				accept = { auto_brackets = { enabled = true } },
				menu = vim.tbl_extend('force', window, {
					max_height = menu_rows, -- autocomplete.menu_height items; the rest scroll
					draw = {
						-- The kind icon on the right; the last column stays free for the scrollbar
						columns = { { 'label' }, { 'kind_icon' } },
						components = {
							label = { width = { max = 50 } },
							kind_icon = {
								text = function(ctx)
									return ctx.kind_icon
								end,
							},
						},
					},
				}),
				documentation = {
					auto_show = true,
					auto_show_delay_ms = 100,
					window = window,
				},
				-- Preview the selected item, or the first one while nothing is selected
				ghost_text = {
					enabled = require('KoalaVim').conf.autocomplete.ghost_text,
					show_without_selection = true,
				},
			},
			fuzzy = {
				implementation = 'prefer_rust_with_warning',
				sorts = {
					function(a, b)
						local ra, rb = kind_rank[a.kind] or 100, kind_rank[b.kind] or 100
						if ra ~= rb then
							return ra < rb
						end
					end,
					'exact',
					'score',
					'sort_text',
				},
			},
			sources = {
				default = {
					'lazydev',
					'lsp',
					'filemention',
					'path',
					'agents_skills',
					'snippy',
					'buffer',
					'fuzzy_herdr',
					'calc',
				},
				per_filetype = vim.tbl_extend('force', prose_sources(), {
					gitcommit = { inherit_defaults = true, 'fuzzy_dictionary', 'git' },
					toml = { 'lsp', 'buffer', 'fuzzy_herdr' }, -- crates.nvim completes through lsp
					['dap-repl'] = { 'omni' },
					dapui_watches = { 'buffer', 'fuzzy_herdr', 'omni' },
				}),
				providers = {
					lazydev = {
						name = 'LazyDev',
						module = 'lazydev.integrations.blink',
						score_offset = 100, -- above LuaLS
					},
					lsp = {
						score_offset = 10,
						max_items = lsp_max_item_count,
						fallbacks = {}, -- buffer words show alongside LSP, not only without it
						transform_items = drop_typed_keywords,
					},
					filemention = {
						name = 'filemention',
						module = 'filemention.sources.blink',
						score_offset = 6,
						async = true,
					},
					path = {
						score_offset = 5,
						opts = {
							trailing_slash = true,
							label_trailing_slash = true,
							-- An agent's prompt is a temp file: `./` there means the agent's folder
							-- (Neovim's cwd), not the temp dir the file is in
							get_cwd = function(ctx)
								if vim.bo[ctx.bufnr].filetype == 'sidekick_koala_prompt' then
									return vim.fn.getcwd()
								end
								return vim.fn.expand(('#%d:p:h'):format(ctx.bufnr))
							end,
						},
					},
					agents_skills = compat(
						'agents_skills',
						{ score_offset = 3, async = true, opts = { fuzzy_backend = 'fzf' } }
					),
					snippy = compat('snippy', { score_offset = 2 }),
					buffer = {
						score_offset = 1,
						max_items = 10,
						opts = { get_bufnrs = visible_bufnrs },
					},
					fuzzy_herdr = compat('fuzzy_herdr', {
						score_offset = 0,
						max_items = 10,
						async = true,
						transform_items = as_text,
					}),
					fuzzy_dictionary = compat('fuzzy_dictionary', {
						score_offset = -5,
						max_items = 7,
						min_keyword_length = 2,
						async = true,
						transform_items = as_text,
					}),
					calc = compat('calc', { score_offset = -5, async = true }),
					git = {
						name = 'Git',
						module = 'blink-cmp-git',
						async = true,
					},
				},
			},
			cmdline = {
				keymap = {
					preset = 'none',
					['<C-Space>'] = { 'show', 'fallback' },
					['<C-n>'] = { 'select_next', 'fallback' },
					['<C-p>'] = { 'select_prev', 'fallback' },
					['<Tab>'] = { 'show_and_insert', 'select_next' },
					['<S-Tab>'] = { 'show_and_insert', 'select_prev' },
				},
				completion = {
					menu = { auto_show = true },
					list = { selection = { preselect = false, auto_insert = true } },
					ghost_text = { enabled = false },
				},
				sources = function()
					if in_search_cmdline() then
						return { 'buffer', 'fuzzy_herdr' }
					end
					if vim.fn.getcmdtype() == ':' then
						local cmd = vim.fn.getcmdline():match('^%s*(%S+)%s')
						if cmd and (IGNORED_CMDS[cmd] or cmd:match('!')) then
							return {}
						end
						return { 'cmdline', 'path' }
					end
					return {}
				end,
			},
			signature = { enabled = false }, -- noice shows signature help
		}, opts)
	end,
	config = function(_, opts)
		-- Before blink sets its own default link, and again after every colorscheme
		local LIGHT_PURPLE = 0xc3a6ff
		-- `amount` of the way from color a to color b
		local function mix(a, b, amount)
			local out = 0
			for shift = 16, 0, -8 do
				local ca, cb = bit.band(bit.rshift(a, shift), 0xff), bit.band(bit.rshift(b, shift), 0xff)
				out = bit.bor(out, bit.lshift(math.floor(ca + (cb - ca) * amount + 0.5), shift))
			end
			return out
		end
		local function set_highlights()
			vim.api.nvim_set_hl(0, 'BlinkCmpGhostText', { link = 'CmpGhostText' })
			vim.api.nvim_set_hl(0, 'BlinkCmpKindText', { fg = LIGHT_PURPLE })
			-- Scrollbar: the track is the menu itself, the thumb a hint of the purple
			local menu_bg = vim.api.nvim_get_hl(0, { name = 'CmpFloat', link = false }).bg
			if menu_bg then
				vim.api.nvim_set_hl(0, 'BlinkCmpScrollBarGutter', { bg = menu_bg })
				vim.api.nvim_set_hl(0, 'BlinkCmpScrollBarThumb', { bg = mix(menu_bg, LIGHT_PURPLE, 0.2) })
			end
		end
		set_highlights()
		vim.api.nvim_create_autocmd('ColorScheme', { callback = set_highlights })
		require('blink.cmp').setup(opts)
	end,
})

-- `blink.compat` runs KoalaVim's nvim-cmp sources inside blink.cmp
table.insert(M, { 'saghen/blink.compat', version = '2.*', lazy = true, opts = {} })

-- Shared dependency for cmp-fuzzy-herdr, cmp-fuzzy-dictionary and cmp-agents-skills
table.insert(M, {
	'KoalaVim/fuzzy.nvim',
	lazy = true,
	dependencies = {
		{ 'romgrk/fzy-lua-native', build = 'make' },
		{ 'nvim-telescope/telescope-fzf-native.nvim', build = 'make' },
		{ 'natecraddock/telescope-zf-native.nvim' },
	},
})

-- Words from neighbouring herdr panes
table.insert(M, { 'KoalaVim/cmp-fuzzy-herdr', dependencies = { 'KoalaVim/fuzzy.nvim' }, lazy = true })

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

-- GitHub issues, PRs and users in commit messages
table.insert(M, { 'Kaiser-Yang/blink-cmp-git', lazy = true })

-- Snippet engine (TextMate/UltiSnips-compatible)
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
	opts = {
		-- In-process LSP: blink's lsp source completes crates and versions
		lsp = { enabled = true, completion = true, actions = true, hover = true },
	},
})

return M
