local M = {}

local health = require('KoalaVim.health')

function M.load(mode, args)
	args = args or ''
	if not M._modes[mode] then
		health.error(string.format("Failed to load `%s` mode (doesn't exists)", mode))
		return
	end

	-- Load mode
	return M._modes[mode](args)
end

local function git_mode(args)
	require('KoalaVim.utils.git').show_tree(args)
	require('KoalaVim.utils.git').show_status()
end

local function git_tree_mode(args)
	require('KoalaVim.utils.git').show_tree(args)
end

local function git_diff_mode(args)
	require('KoalaVim.utils.git').show_diff(args)

	vim.schedule(function()
		vim.cmd('tabonly') -- Close other tab pages
	end)
end

local function ai_mode(args)
	local general = require('KoalaVim.utils.ai.general')
	local parts = vim.split(vim.trim(args or ''), '%s+', { trimempty = true })
	local tool = table.remove(parts, 1)
	-- A leading flag means no tool was given: the flags go to the default tool
	if tool and vim.startswith(tool, '-') then
		table.insert(parts, 1, tool)
		tool = nil
	end
	if tool and tool ~= '' then
		general.set_default_tool(tool)

		-- cswap: first arg is the account (goes before `--`), the rest are claude params.
		-- A leading flag means no account was given.
		if tool == 'cswap' and parts[1] and not vim.startswith(parts[1], '-') then
			local config = require('sidekick.config')
			config.cli.tools.cswap = require('KoalaVim.utils.ai.claude').cswap_tool(table.remove(parts, 1))
		end
	else
		-- No tool given: fall back to `ai.default_tool`
		tool = general.get_default_tool()
	end

	-- `kv --ai --prompt <msg>`: the agent's first message, as its last argument (`claude "<msg>"`).
	-- Its own env var, since KOALA_ARGS is split on whitespace. Cleared so the agent's shells don't
	-- inherit it, and not sent again when Neovim restarts (the conversation is resumed instead).
	local prompt = vim.env.KOALA_AI_PROMPT
	vim.env.KOALA_AI_PROMPT = nil
	if vim.env.KOALA_RESTART or prompt == '' then
		prompt = nil
	end

	-- Give `name` the remaining args. Applied once a tool is known: right away, or after the
	-- picker when there's no default tool (so flags like `ai --continue` aren't dropped).
	local applied = false
	local function apply_args(name)
		applied = true
		local tool_parts = vim.deepcopy(parts)

		-- On restart, resume the previous claude conversation unless args already pick a session
		if vim.env.KOALA_RESTART and general.tool_agent(name) == 'claude' then
			local resumes = { ['--continue'] = true, ['-c'] = true, ['--resume'] = true, ['-r'] = true }
			local has_resume = vim.iter(tool_parts):any(function(p)
				return resumes[p] or vim.startswith(p, '--resume=')
			end)
			if not has_resume then
				table.insert(tool_parts, '--continue')
			end
		end

		if vim.tbl_isempty(tool_parts) and not prompt then
			return true
		end
		local config = require('sidekick.config')
		local tool_config = config.cli.tools[name]
		if not tool_config then
			health.error(('Unknown Sidekick tool `%s`'):format(name))
			return false
		end

		local cmd = vim.deepcopy(config.get_tool(name).cmd)
		vim.list_extend(cmd, tool_parts)
		tool_config.cmd = cmd
		if prompt then
			-- Only the first session gets the message: later ones start with the args alone.
			tool_config.cmd = vim.list_extend(vim.deepcopy(cmd), { prompt })
			vim.api.nvim_create_autocmd('User', {
				pattern = 'SidekickCliAttach',
				once = true,
				callback = function()
					tool_config.cmd = cmd
				end,
			})
		end
		return true
	end

	if tool and not apply_args(tool) then
		return
	end

	general.with_default_tool(function(opts)
		-- Tool picked in the picker (no default tool): give it the args now
		if not applied and opts.name and not apply_args(opts.name) then
			return
		end
		require('sidekick.cli.state').with(function(state, _, created)
			if (state.session.backend == 'herdr' or state.session.backend == 'herdr_app') and not state.terminal then
				if vim.env.KOALA_MODE == 'ai' and vim.bo.filetype ~= 'alpha' then
					require('alpha').start(false)
				end
				if not created then
					return
				end
			end
			if state.terminal then
				if state.terminal:is_running() then
					state.terminal:focus()
				end
				vim.defer_fn(function()
					local win = state.terminal.win
					if win and vim.api.nvim_win_is_valid(win) then
						vim.api.nvim_win_call(win, function()
							general.zoom_sidekick(state, true)
						end)
					end
				end, 200)
			else
				state.session:focus()
				general.zoom_sidekick(state, true)
			end
		end, { attach = true, show = true, focus = false, filter = { name = opts.name } })
	end)
end

--- `kv --edit-prompt --pane <file>`: the light KoalaVim an agent's prompt is edited in. The file is
--- the current buffer, made a prompt buffer like the Ctrl-E split's (`sidekick_koala_prompt`,
--- markdown under it), with no dashboard and no session. `bridge_editor` takes it from there.
local function edit_prompt_mode(args)
	local file = vim.env.KOALA_EDIT_PROMPT_FILE
	if not file or file == '' then
		file = vim.trim(args or '')
	end
	if file ~= '' and vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p') ~= vim.fn.fnamemodify(file, ':p') then
		vim.cmd.edit(vim.fn.fnameescape(file))
	end
	vim.wo.wrap = true
	vim.wo.linebreak = true
	-- the Ctrl-E split's prompt buffer: its filetype and completion, insert mode at the end of the
	-- text (where a prompt continues), <C-f> / <C-b> for paths
	require('KoalaVim.utils.ai.general').setup_prompt_buffer(vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win())
	require('KoalaVim.utils.ai.bridge_editor').setup_prompt_pane()
	vim.api.nvim_exec_autocmds('User', { pattern = 'KoalaEditPromptReady', modeline = false })
end

M._modes = {
	['edit-prompt'] = edit_prompt_mode,
	git = git_mode,
	git_tree = git_tree_mode,
	git_diff = git_diff_mode,
	ai = ai_mode,
}

return M
