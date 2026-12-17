local M = {}

M.lualine_opts = {}

local function get_current_lsp_server_name()
	local msg = 'n/a'
	local clients = vim.lsp.get_clients()
	local buf_nr = vim.api.nvim_get_current_buf()
	if next(clients) == nil then
		return msg
	end
	for _, client in ipairs(clients) do
		if client.attached_buffers[buf_nr] then
			return client.name
		end
	end
	return msg
end

local function gen_info_string(icon, desc, icons_only)
	if icons_only then
		return icon
	end

	if icon == nil then
		return desc
	end

	return icon .. ' ' .. desc
end

local function lsp_count_str(lsp_count, type)
	local workspace = lsp_count.workspace[type]
	local file = lsp_count.file[type]

	local ret = ''
	if lsp_count.location.type == type then
		ret = tostring(lsp_count.location.index) .. '/'
	end

	ret = ret .. tostring(file)

	if workspace > file then
		ret = ret .. '(' .. tostring(workspace) .. ')'
	end

	return ret
end

local function refresh_status_line()
	-- print('refresh_status_line')
	require('lualine').refresh({
		scope = 'window',
		place = { 'statusline' },
	})
	-- vim.cmd('redrawstatus')
end

function REFRESH_LSP_COUNT()
	-- TODO: config
	if true then
		return
	end
	require('dr-lsp').lspCountTable(0)

	require('lualine').refresh({
		scope = 'window',
		place = { 'statusline' },
	})
end

local function get_lsp_count()
	-- TODO: config
	if true then
		return ''
	end

	local lsp_count = require('dr-lsp').lspCountTable(500, refresh_status_line)
	if lsp_count == nil then
		return ''
	end

	return string.format(
		'𝙍 %s 𝘿 %s',
		lsp_count_str(lsp_count, 'references'),
		lsp_count_str(lsp_count, 'definitions')
	)
end

local function get_codediff_path()
	if not package.loaded['codediff.ui.lifecycle'] then
		return nil
	end
	local lifecycle = require('codediff.ui.lifecycle')
	local buf = vim.api.nvim_get_current_buf()
	local tabpage = lifecycle.find_tabpage_by_buffer(buf)
	if not tabpage then
		return nil
	end
	local session = lifecycle.get_session(tabpage)
	if not session then
		return nil
	end
	local path
	if buf == session.original_bufnr then
		path = session.original_path
	elseif buf == session.modified_bufnr then
		path = session.modified_path
	elseif buf == session.result_bufnr then
		path = session.modified_path
	end
	if not path or path == '' then
		return nil
	end
	local root = session.git_root and session.git_root:gsub('/$', '') or nil
	if root and path:sub(1, #root + 1) == root .. '/' then
		path = path:sub(#root + 2)
	end
	return path
end

--- `kv --edit-prompt`: the git branch of the folder the agent runs in (Neovim's cwd), read once
local _edit_prompt_branch
local function edit_prompt_branch()
	if _edit_prompt_branch == nil then
		local out = vim.system({ 'git', 'branch', '--show-current' }, { cwd = vim.fn.getcwd(), text = true }):wait()
		_edit_prompt_branch = out.code == 0 and vim.trim(out.stdout or '') or ''
	end
	return _edit_prompt_branch
end

--- `kv --edit-prompt`: "Claude prompt" for the agent's temp file (`claude-prompt-<id>.md`) instead
--- of its path, with the modified mark; nil for any other buffer
local function edit_prompt_name()
	if vim.env.KOALA_MODE ~= 'edit-prompt' or vim.bo.filetype ~= 'sidekick_koala_prompt' then
		return nil
	end
	local agent = vim.fn.expand('%:t'):match('^(%a+)%-prompt')
	local name = agent and (agent:sub(1, 1):upper() .. agent:sub(2) .. ' prompt') or 'Prompt'
	return vim.bo.modified and (name .. ' [+]') or name
end

function M.setup_lualine(is_half, opts)
	if vim.g.koala_mux_editor then
		vim.opt.laststatus = 0
		vim.opt.winbar = ''
		return
	end

	if opts then
		M.lualine_opts = opts
	end

	local icons_only = require('KoalaVim').conf.ui.statusline.icons_only
	if is_half then
		icons_only = true
	end

	local info_seperator = ' │ '
	local hard_info_seperator = ' │ '
	if icons_only then
		info_seperator = ' '
	end

	local y_section = {
		{
			function()
				return require('gitblame').get_current_blame_text()
			end,
			cond = function()
				return package.loaded['gitblame'] and require('gitblame').is_blame_text_available()
			end,
		},
	}

	-- TODO: export to ofirkai.nvim

	local lualine_a = nil
	local lualine_b = nil
	local lualine_y = nil
	local lualine_z = nil

	local kvim_icons = require('KoalaVim.utils.icons')

	local diagnostics_section = {
		'diagnostics',
		symbols = kvim_icons.pad_right(kvim_icons.diagnostics, ' '),
	}

	-- nvim-lualine/lualine.nvim
	if is_half then
		lualine_a = { { 'mode', separator = { left = '', right = '' }, padding = 0 } }
		lualine_b = {}
		lualine_y = {}
		lualine_z = {
			{ 'filetype', icon_only = true, separator = '', padding = 0 },
			{ 'location', padding = 0 },
			{ 'progress', padding = { left = 0, right = 1 } },
		}
	else
		lualine_a = { { 'mode', separator = { left = '' } } }
		lualine_b = { { 'branch', icon = '' }, 'diff', diagnostics_section }
		if vim.env.KOALA_MODE == 'edit-prompt' then
			-- the prompt file is a temp file outside any repo: show the agent's folder's branch
			lualine_b = { { edit_prompt_branch, icon = '' } }
		end
		lualine_y = y_section
		lualine_z = {
			{ 'filetype', padding = 0, separator = ' ' },
			{ 'location', padding = 0, separator = ' ' },
			{ 'progress', padding = { left = 0, right = 1 } },
		}
	end

	local colors = {
		blue = '#80a0ff',
		dark_blue = '#688AA8',
		dark_blue_inactive = '#405b73',
		cyan = '#79dac8',
		black = '#080808',
		white = '#b4b4b4',
		real_white = '#c7c7c7',
		blueish_white = '#b8bdd4',
		red = '#ff5189',
		violet = '#d183e8',
		mid_blue = '#053957',
		dark_grey = '#2c2c2c',

		c_fg = '#051829',

		background_from_theme = '#080c10',
	}

	local bubbles_theme = {
		normal = {
			a = { fg = colors.black, bg = colors.dark_blue },
			b = { fg = colors.real_white, bg = colors.mid_blue },
			c = { fg = colors.blueish_white, bg = colors.c_fg },
		},

		insert = { a = { fg = colors.black, bg = '#8071A8' } },
		command = { a = { fg = colors.black, bg = '#A669A8' } },
		visual = { a = { fg = colors.black, bg = '#4CA86F' } },
		replace = { a = { fg = colors.black, bg = '#60A8A4' } },
		terminal = { a = { fg = colors.black, bg = '#b35477' } },

		inactive = {
			a = { fg = colors.black, bg = colors.black },
			b = { fg = colors.white, bg = colors.dark_grey },
			c = { fg = colors.white, bg = colors.background_from_theme },
		},
	}

	local winbar = {
		lualine_b = {
			{
				'filename',
				path = 0,
				-- color = { fg = colors.black, bg = '#60A8A4' },
				fmt = function(str)
					return get_codediff_path() or str
				end,
			},
		},
		lualine_c = {
			{
				function()
					return require('nvim-navic').get_location()
				end,
				cond = function()
					return package.loaded['nvim-navic'] and require('nvim-navic').is_available()
				end,
			},
			{
				function()
					return require('jsonpath').get()
				end,
				cond = function()
					if not package.loaded['jsonpath'] then
						return false
					end
					local ft = vim.api.nvim_buf_get_option(0, 'filetype')
					return ft == 'json' or ft == 'jsonc'
				end,
			},
		},
	}

	local inactive_winbar = {}
	local inactive_diagnostics_section = vim.tbl_extend('force', diagnostics_section, { separator = ' ', padding = 0 })

	-- inactive_winbar.lualine_b = winbar.lualine_b
	inactive_winbar.lualine_b = {
		{
			'filename',
			path = 1,
			fmt = function(str)
				return get_codediff_path() or str
			end,
		},
	}
	inactive_winbar.lualine_c = {
		{
			function()
				-- empty for consistent left padding
				return ' '
			end,
			separator = '',
			padding = 0,
		},
		{ 'diff', separator = ' ', padding = 0 },
		inactive_diagnostics_section,
	}

	require('lualine').setup({
		options = {
			-- theme = M.lualine_opts.options.theme,
			theme = bubbles_theme,
			icons_enabled = true,
			path = 1,
			always_divide_middle = false,
			disabled_filetypes = {
				winbar = {
					'gitcommit',
					'NvimTree',
					'toggleterm',
					'fugitive',
					'floggraph',
					'git',
					'gitrebase',
					'quickfix',
					'alpha',
					'Trouble',
					'sidekick_terminal',
					'sidekick_koala_prompt',
					'codediff-explorer',
					'codediff-history',
					'undo-diff',
					'undo-tree',
					'NeogitStatus',
				},
			},
			globalstatus = true,

			-- Bubbles
			component_separators = '|',
			section_separators = { left = '', right = '' },
		},
		sections = {
			lualine_a = lualine_a,
			lualine_b = lualine_b,
			lualine_c = {
				{
					'filename',
					shorting_target = 0,
					icon = '',
					fmt = function(str)
						return get_codediff_path() or edit_prompt_name() or str
					end,
				},
			},
			lualine_x = {
				{
					function()
						return package.loaded['bracket-repeat'] and require('bracket-repeat').get_active_bind()
					end,
					cond = function()
						return package.loaded['bracket-repeat'] and require('bracket-repeat').is_active()
					end,
					separator = info_seperator,
					padding = 0,
				},
				{
					function()
						if HELPERS[vim.bo.ft] then
							return HELPERS[vim.bo.ft]
						end

						return ''
					end,
					separator = info_seperator,
					padding = 0,
				},
				{
					function()
						return gen_info_string('', 'RECORDING', icons_only) .. ' ' .. vim.fn.reg_recording()
					end,
					cond = function()
						return vim.fn.reg_recording() ~= ''
					end,
					separator = info_seperator,
					padding = 0,
				},
				{
					-- the attached AI session (<leader>as): its herdr-app number and title
					function()
						return require('KoalaVim.utils.ai.sessions').status
					end,
					cond = function()
						return package.loaded['KoalaVim.utils.ai.sessions'] ~= nil
							and require('KoalaVim.utils.ai.sessions').status ~= nil
					end,
					separator = info_seperator,
					padding = 0,
				},
				{
					get_lsp_count,
					separator = hard_info_seperator,
					padding = 0,
				},
				{
					'searchcount',
					cond = function()
						local search_count = vim.fn.searchcount({ max_count = 1 }).total

						return search_count ~= nil and search_count > 0
					end,
					fmt = function(str)
						return str:gsub('[%[%]]', '')
					end,
					icon = '',
					separator = hard_info_seperator,
					padding = 0,
				},
				{
					function()
						local info = require('codediff').get_hunk_info()
						local s = string.format(
							'%s %d/%d',
							gen_info_string('', 'Hunks', icons_only),
							info.current,
							info.total
						)
						if info.current_length > 10 then
							s = s .. string.format('[%d lines]', info.current_length)
						end
						return s
					end,
					cond = function()
						return package.loaded['codediff'] and require('codediff').get_hunk_info() ~= nil
					end,
					separator = hard_info_seperator,
					padding = 0,
				},
				{
					function()
						return package.loaded['octo'] and vim.g.octo_viewer
					end,
					cond = function()
						return package.loaded['octo'] and vim.g.octo_viewer ~= nil
					end,
					icon = '',
					separator = info_seperator,
					padding = 0,
				},
				{
					-- TODO: add more info (shift width and such)
					function()
						if vim.b.Koala_tabs then
							return gen_info_string('', 'Tabs', icons_only)
						else
							return gen_info_string('󱁐', 'Spaces', icons_only)
						end
					end,
					separator = info_seperator,
					padding = 0,
				},
				{
					function()
						if KOALA_SESSION_LOADED or KOALA_AUTOSAVE_SESSION then
							return gen_info_string('', 'Session', icons_only)
						else
							return gen_info_string('', 'No Session', icons_only)
						end
					end,
					separator = info_seperator,
					padding = 0,
				},
				{
					get_current_lsp_server_name,
					-- no language server on a prompt: say nothing rather than "n/a"
					cond = function()
						return vim.env.KOALA_MODE ~= 'edit-prompt' or get_current_lsp_server_name() ~= 'n/a'
					end,
					icon = gen_info_string(nil, ' LSP:', icons_only),
					padding = { left = 0, right = 1 },
					separator = info_seperator,
				},
			},
			lualine_y = lualine_y,
			lualine_z = lualine_z,
		},
		-- the light edit-prompt pane (`kv --edit-prompt`) is one buffer: no winbar
		winbar = vim.env.KOALA_MODE ~= 'edit-prompt' and winbar or {},
		inactive_winbar = vim.env.KOALA_MODE ~= 'edit-prompt' and inactive_winbar or {},
	})
end

return M
