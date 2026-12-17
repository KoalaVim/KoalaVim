local M = {}

local SUPPORTED_AGENTS = { cursor = true, claude = true, codex = true, pi = true }

-- Sidekick tools that wrap another agent's CLI (tool name -> agent)
local TOOL_AGENT = { cswap = 'claude' }

---@param tool_name string
---@return string
local function tool_agent(tool_name)
	return TOOL_AGENT[tool_name] or tool_name
end
M.tool_agent = tool_agent

local GET_PROMPT = {
	claude = function()
		return require('KoalaVim.utils.ai.claude').get_prompt
	end,
	codex = function()
		return require('KoalaVim.utils.ai.codex').get_prompt
	end,
	cursor = function()
		return require('KoalaVim.utils.ai.cursor').get_prompt
	end,
}

local DOWN = '\x1b[B' -- down arrow
local END_OF_LINE = '\x05' -- ctrl-e

-- `key` is sent to the terminal to clear the current prompt.
-- claude/cursor: ctrl-c clears the whole prompt in one shot.
-- codex: ctrl-u only clears a single line, so `per_line` makes us first move to
-- the end of the prompt (down once per line, then end-of-line) and then send the
-- key once per line (see send_to_sidekick).
local CLEAR_KEYS = {
	claude = { key = '\x03' },
	codex = { key = '\x15', per_line = true },
	cursor = { key = '\x03' },
}

local PROMPT_PATTERNS = {
	claude = '❯',
	codex = '^›',
	cursor = ' ┌─',
}

local PROMPT_START_ANCHOR = {
	claude = '❯',
	codex = '^›',
	cursor = '→',
}

local PROMPT_ANCHOR_OFFSETS = {
	claude = { row = -2, col = 1 },
	codex = { row = -3, col = 0 },
	cursor = { row = -2, col = 0 },
}

local CURSOR_ANCHOR_OFFSETS = {
	claude = { row = -2, col = 1 },
	codex = { row = -3, col = 0 },
	cursor = { row = -5, col = 0 },
	pi = { row = -2, col = 0 },
}

local QUESTION_TUI_HANDLER = {
	cursor = function(prompt_lines)
		local cur = require('KoalaVim.utils.ai.cursor')
		if not cur.is_question_tui(prompt_lines) then
			return nil
		end
		return cur.get_question_prompt(prompt_lines), { key = '\x15' }
	end,
}

--- Debug why a key (default: space) feels slow in the current terminal buffer.
--- Call from the sidekick terminal buffer (after `<C-\><C-n>` to exit term mode):
---   :lua require('KoalaVim.utils.ai.general').debug_slow_key()
---   :lua require('KoalaVim.utils.ai.general').debug_slow_key('<Tab>')
---@param key? string  lhs to inspect (default ' ')
function M.debug_slow_key(key)
	key = key or ' '
	local norm_key = vim.api.nvim_replace_termcodes(key, true, true, true)
	local out = {}

	out.buffer = vim.api.nvim_get_current_buf()
	out.filetype = vim.bo.filetype
	out.timeout = vim.o.timeout
	out.timeoutlen = vim.o.timeoutlen
	out.ttimeout = vim.o.ttimeout
	out.ttimeoutlen = vim.o.ttimeoutlen

	-- Direct lookups
	out.maparg_t = vim.fn.maparg(norm_key, 't', false, true)
	out.mapcheck_t = vim.fn.mapcheck(norm_key, 't')

	-- Every t-mode mapping whose lhs starts with (or equals) this key
	local function matches(lhs)
		local lhs_norm = vim.api.nvim_replace_termcodes(lhs, true, true, true)
		return lhs_norm:sub(1, #norm_key) == norm_key
	end

	out.global_t_prefix = {}
	for _, m in ipairs(vim.api.nvim_get_keymap('t')) do
		if matches(m.lhs) then
			table.insert(out.global_t_prefix, { lhs = m.lhs, rhs = m.rhs, desc = m.desc, sid = m.sid })
		end
	end

	out.buffer_t_prefix = {}
	for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 't')) do
		if matches(m.lhs) then
			table.insert(out.buffer_t_prefix, { lhs = m.lhs, rhs = m.rhs, desc = m.desc, sid = m.sid })
		end
	end

	-- Active on_key handlers (can also impose per-keystroke cost)
	out.on_key_ns_count = 0
	for _ in pairs(vim.api.nvim_get_namespaces()) do
		out.on_key_ns_count = out.on_key_ns_count + 1
	end

	vim.print(out)
	return out
end

-- Session-scoped default tool, initialized from koala config
local _default_tool = nil

function M.get_default_tool()
	if _default_tool then
		return _default_tool
	end
	local conf = require('KoalaVim').conf
	if conf and conf.ai and conf.ai.default_tool and conf.ai.default_tool ~= vim.NIL then
		return conf.ai.default_tool
	end
	return nil
end

function M.set_default_tool(name)
	_default_tool = name
end

local function context_message(kind)
	return ({
		this = '{this}',
		file = '{file}',
		selection = '{selection}',
	})[kind]
end

local function find_prompt_win()
	local current_win = vim.api.nvim_get_current_win()
	if vim.bo[vim.api.nvim_win_get_buf(current_win)].filetype == 'sidekick_koala_prompt' then
		return current_win
	end

	for _, win in ipairs(vim.api.nvim_list_wins()) do
		if vim.api.nvim_win_is_valid(win) then
			local buf = vim.api.nvim_win_get_buf(win)
			if vim.bo[buf].filetype == 'sidekick_koala_prompt' then
				return win
			end
		end
	end
end

--- `ai.focus.<key>`: whether to focus the agent, or `default` when unset.
---@param key 'after_edit'|'on_send'
---@param default boolean
local function focus_conf(key, default)
	local conf = require('KoalaVim').conf
	local focus = conf and conf.ai and conf.ai.focus
	local value = type(focus) == 'table' and focus[key] or nil
	if type(value) == 'boolean' then
		return value
	end
	return default
end

--- Focus the agent once its prompt has been edited (`ai.focus.after_edit`).
function M.focus_after_edit()
	return focus_conf('after_edit', true)
end

--- Focus the agent on the other sends: context, files, prompts (`ai.focus.on_send`, off by default).
function M.focus_on_send()
	return focus_conf('on_send', false)
end

function M.focus_prompt_win()
	local win = find_prompt_win()
	if win and win ~= vim.api.nvim_get_current_win() then
		vim.schedule(function()
			if vim.api.nvim_win_is_valid(win) then
				vim.api.nvim_set_current_win(win)
			end
		end)
		return true
	end
	return false
end

---@param text sidekick.Text[]
local function insert_text_in_prompt(text)
	local prompt_win = find_prompt_win()
	if not prompt_win then
		return false
	end

	local lines = require('sidekick.text').lines(text)
	if vim.tbl_isempty(lines) then
		return true
	end

	vim.api.nvim_set_current_win(prompt_win)
	vim.api.nvim_put(lines, '', true, true)
	return true
end

-- Modules exposing `context_text(kind)` -> (text, handled) for special buffers.
local context_providers = {
	'KoalaVim.utils.plugins.codediff',
	'KoalaVim.utils.plugins.nvim_tree',
}

--- Returns the first provider-handled context text, or `nil, false` if none handled.
local function provider_context(kind)
	for _, mod in ipairs(context_providers) do
		local text, handled = require(mod).context_text(kind)
		if handled then
			return text, true
		end
	end
	return nil, false
end

local function render_context(kind)
	local text, handled = provider_context(kind)
	if handled then
		return text, true
	end

	local msg = context_message(kind)
	if not msg then
		return nil, false
	end

	local _, rendered = require('sidekick.cli').render({ msg = msg })
	return rendered, rendered ~= nil
end

local function send_provider_context(kind)
	local text, handled = provider_context(kind)
	if handled then
		if text then
			M.with_default_tool(require('sidekick.cli').send, { text = text, focus = M.focus_on_send() })
		end
		return true
	end
	return false
end

function M.send_context(kind)
	if find_prompt_win() then
		local text, handled = render_context(kind)
		if handled then
			if text then
				insert_text_in_prompt(text)
			end
			return
		end
	end

	if send_provider_context(kind) then
		return
	end

	local msg = context_message(kind)
	if msg then
		M.with_default_tool(require('sidekick.cli').send, { msg = msg, focus = M.focus_on_send() })
	end
end

--- Runs a sidekick cli function with the default tool.
--- If a default is set, calls the action directly with that tool name.
--- Otherwise, prompts an installed-only selection first.
---@param action fun(opts: table)
---@param extra? table additional args to merge
function M.with_default_tool(action, extra)
	-- An attached session (e.g. picked with <leader>as) is the target, whatever its tool:
	-- filtering by the default tool would start a new session beside it.
	local ok, Session = pcall(require, 'sidekick.cli.session')
	if ok and next(Session.attached()) then
		action(vim.deepcopy(extra or {}))
		return
	end
	local name = M.get_default_tool()
	if name then
		local args = { name = name }
		if extra then
			args = vim.tbl_extend('force', args, extra)
		end
		action(args)
	else
		require('sidekick.cli').select({
			filter = { installed = true },
			cb = function(state)
				if state then
					_default_tool = state.tool.name
					local args = { name = state.tool.name }
					if extra then
						args = vim.tbl_extend('force', args, extra)
					end
					action(args)
				end
			end,
		})
	end
end

local zoom_tabpage = nil
local zoom_orig_win = nil
local zoom_ref_opts = nil

local COPY_WIN_OPTS = {
	'winhighlight',
	'signcolumn',
	'number',
	'relativenumber',
	'wrap',
	'cursorline',
	'cursorcolumn',
	'colorcolumn',
	'fillchars',
	'list',
	'listchars',
	'sidescrolloff',
	'statuscolumn',
	'spell',
	'winbar',
}

-- Capture user's default option values at module load time (before sidekick pollutes globals)
local DEFAULT_WIN_OPTS = {}
for _, opt in ipairs(COPY_WIN_OPTS) do
	DEFAULT_WIN_OPTS[opt] = vim.api.nvim_get_option_value(opt, { scope = 'global' })
end
DEFAULT_WIN_OPTS['winhighlight'] = ''

--- Options of the first regular file window in the tab. Terminals, dashboards
--- etc. (buftype ~= '') are skipped.
local function get_ref_win_opts()
	local tab = vim.api.nvim_get_current_tabpage()
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
		local win_config = vim.api.nvim_win_get_config(w)
		if win_config.relative == '' then
			if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == '' then
				local opts = {}
				for _, opt in ipairs(COPY_WIN_OPTS) do
					opts[opt] = vim.wo[w][opt]
				end
				return opts
			end
		end
	end
	return vim.tbl_extend('force', {}, DEFAULT_WIN_OPTS)
end

local function check_agent()
	local agent = M.get_attached_agent()
	if not agent then
		vim.notify('No AI agent attached', vim.log.levels.WARN)
		return nil
	end
	if not SUPPORTED_AGENTS[agent] then
		vim.notify('Unsupported AI agent: ' .. agent, vim.log.levels.WARN)
		return nil
	end
	return agent
end

--- Send `content` to the attached sidekick CLI, clearing whatever is
--- currently in the prompt first, and record it in prompt history.
---@param content string
---@param agent string
---@param clear_count? integer how many lines the current prompt has (default 1)
---@param clear_override? { key: string, per_line?: boolean }
function M.send_to_sidekick(content, agent, clear_count, clear_override)
	if content == '' then
		return
	end
	require('KoalaVim.utils.ai.history').append(content, agent)
	require('sidekick.cli.state').with(function(state)
		local termbufid = state.terminal.buf
		local clear = clear_override or CLEAR_KEYS[tool_agent(state.tool.name)] or { key = '\x03' }
		local chan = vim.bo[termbufid].channel

		-- Clear whatever is currently in the prompt.
		if clear.per_line then
			local nlines = math.max(clear_count or 1, 1)
			-- Move to the end of the prompt (down once per line, then end-of-line),
			-- then clear each line.
			local seq = DOWN:rep(nlines) .. END_OF_LINE .. clear.key:rep(nlines * 2)
			vim.api.nvim_chan_send(chan, seq)
		else
			vim.api.nvim_chan_send(chan, clear.key)
		end

		state.session:send(content)
	end, {
		attach = true,
		filter = {},
		focus = M.focus_after_edit(),
		show = true,
	})
end

--- Opens a split with a temporary buffer for editing a prompt and sends it
--- to the sidekick CLI on close. `initial_lines` is the prefilled content.
---@param agent string
---@param initial_lines string[]
---@param term_win integer the window to refocus after closing
---@param clear_override? { key: string, per_line?: boolean }
---@param single_line? boolean join lines with spaces before sending
---@param bufid integer
---@param win_id integer
local function setup_prompt_split(bufid, win_id)
	vim.bo[bufid].filetype = 'sidekick_koala_prompt'
	vim.api.nvim_feedkeys('G$a', 'n', false)

	---@param items sidekick.context.Loc[]
	local paste_to_buffer_cb = function(items)
		local Loc = require('sidekick.cli.context.location')
		local ret = { { ' ' } } ---@type sidekick.Text
		for _, item in ipairs(items) do
			local file = Loc.get(item, { kind = 'file' })[1]
			if file then
				vim.list_extend(ret, file)
				ret[#ret + 1] = { ' ' }
			end
		end
		vim.schedule(function()
			local text = table.concat(
				vim.tbl_map(function(c)
					return c[1]
				end, ret),
				''
			)
			if vim.api.nvim_win_is_valid(win_id) then
				vim.api.nvim_set_current_win(win_id)
				vim.api.nvim_put({ text }, '', true, true)
			end
		end)
	end

	-- sidekick loads on the first pick, not with the prompt (the light edit-prompt pane)
	local function pick(source)
		local Picker = require('sidekick.cli.picker')
		Picker.get().open(source, paste_to_buffer_cb, Picker.opts(source))
	end

	vim.keymap.set({ 'n', 'i' }, '<C-f>', function()
		pick('files')
	end, { buffer = bufid })

	vim.keymap.set({ 'n', 'i' }, '<C-b>', function()
		pick('buffers')
	end, { buffer = bufid })
end

--- Make `bufid` (shown in `win_id`) a prompt buffer like the Ctrl-E split's: the
--- `sidekick_koala_prompt` filetype (its completion sources), insert mode at the end of the text,
--- and `<C-f>` / `<C-b>` to paste file and buffer paths. `kv --edit-prompt`'s light pane uses it.
M.setup_prompt_buffer = setup_prompt_split

---@type { win: integer, row: number, col: number }?
local _prompt_anchor = nil

local function capture_prompt_anchor(agent)
	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_win_get_buf(win)
	local pattern = PROMPT_START_ANCHOR[agent]
	if not pattern and agent == 'pi' then
		local conf = require('KoalaVim').conf
		local anchor = conf and conf.ai and conf.ai.pi_prompt_anchor
		if anchor and anchor ~= vim.NIL then
			pattern = anchor
		end
	end

	local debug = vim.env.DEBUG_INLINE_FLOAT

	if pattern then
		local offsets = PROMPT_ANCHOR_OFFSETS[agent] or { row = 0, col = 0 }
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		for i = #lines, 1, -1 do
			if lines[i]:find(pattern) then
				_prompt_anchor = { win = win, row = i + offsets.row, col = offsets.col }
				if debug then
					vim.print(
						string.format(
							'[inline-float] capture: agent=%s source=pattern pattern=%q matched_line=%d line=%q offsets=(%d,%d) result=(%d,%d) buf_lines=%d',
							agent,
							pattern,
							i,
							lines[i],
							offsets.row,
							offsets.col,
							_prompt_anchor.row,
							_prompt_anchor.col,
							#lines
						)
					)
				end
				return
			end
		end
		if debug then
			vim.print(
				string.format(
					'[inline-float] capture: agent=%s pattern=%q not found, falling back to cursor',
					agent,
					pattern
				)
			)
		end
	end

	local offsets = CURSOR_ANCHOR_OFFSETS[agent] or { row = 0, col = 0 }
	local pos = vim.api.nvim_win_get_cursor(win)
	_prompt_anchor = { win = win, row = pos[1] + offsets.row, col = offsets.col }
	if debug then
		vim.print(
			string.format(
				'[inline-float] capture: agent=%s source=cursor cursor_row=%d offsets=(%d,%d) result=(%d,%d)',
				agent,
				pos[1],
				offsets.row,
				offsets.col,
				_prompt_anchor.row,
				_prompt_anchor.col
			)
		)
	end
end

--- Inline float fills its anchor window from (row, col) to the bottom-right.
local function inline_float_size(anchor_win, row, col)
	local float_conf = require('KoalaVim').conf.ai.inline_float
	local raw_width = vim.api.nvim_win_get_width(anchor_win) - col - 2
	local raw_height = vim.api.nvim_win_get_height(anchor_win) - row - 2
	return math.max(float_conf.min_width, raw_width), math.max(float_conf.min_height, raw_height), raw_width, raw_height
end

local function open_prompt_inline_float(bufid)
	local anchor = _prompt_anchor
	_prompt_anchor = nil

	local win_opts = {
		border = 'rounded',
		style = 'minimal',
	}

	local debug = vim.env.DEBUG_INLINE_FLOAT
	local conf = require('KoalaVim').conf
	local float_conf = conf and conf.ai and conf.ai.inline_float or {}
	local min_width = float_conf.min_width or 1
	local min_height = float_conf.min_height or 1

	if anchor and vim.api.nvim_win_is_valid(anchor.win) then
		local win_width = vim.api.nvim_win_get_width(anchor.win)
		local win_height = vim.api.nvim_win_get_height(anchor.win)
		local raw_width, raw_height
		win_opts.width, win_opts.height, raw_width, raw_height = inline_float_size(anchor.win, anchor.row, anchor.col)
		win_opts.relative = 'win'
		win_opts.win = anchor.win
		win_opts.row = anchor.row
		win_opts.col = anchor.col
		if debug then
			if raw_width <= 0 or raw_height <= 0 then
				vim.print(
					string.format(
						'[inline-float] CLAMPED: raw_size=%dx%d clamped_size=%dx%d',
						raw_width,
						raw_height,
						win_opts.width,
						win_opts.height
					)
				)
			end
			vim.print(
				string.format(
					'[inline-float] anchor=win(%d) win_size=%dx%d anchor_pos=(%d,%d) raw_size=%dx%d computed_size=%dx%d buf_lines=%d',
					anchor.win,
					win_width,
					win_height,
					anchor.row,
					anchor.col,
					raw_width,
					raw_height,
					win_opts.width,
					win_opts.height,
					vim.api.nvim_buf_line_count(bufid)
				)
			)
		end
	else
		local win_width = vim.api.nvim_win_get_width(0)
		local win_height = vim.api.nvim_win_get_height(0)
		local winline = vim.fn.winline()
		local raw_height = win_height - winline
		win_opts.relative = 'cursor'
		win_opts.width = math.max(min_width, win_width)
		win_opts.height = math.max(min_height, raw_height)
		win_opts.row = 1
		win_opts.col = 0
		if debug then
			if raw_height <= 0 then
				vim.print(
					string.format(
						'[inline-float] CLAMPED: raw_height=%d clamped_height=%d',
						raw_height,
						win_opts.height
					)
				)
			end
			vim.print(
				string.format(
					'[inline-float] anchor=cursor win_size=%dx%d winline=%d raw_height=%d computed_size=%dx%d buf_lines=%d',
					win_width,
					win_height,
					winline,
					raw_height,
					win_opts.width,
					win_opts.height,
					vim.api.nvim_buf_line_count(bufid)
				)
			)
		end
	end

	if debug then
		vim.print('[inline-float] win_opts=' .. vim.inspect(win_opts))
	end

	-- Open unfocused so a cursor-relative float can still be moved relative to the TUI cursor
	local win = vim.api.nvim_open_win(bufid, false, win_opts)

	if debug then
		vim.print(
			string.format(
				'[inline-float] result: win=%d actual_size=%dx%d',
				win,
				vim.api.nvim_win_get_width(win),
				vim.api.nvim_win_get_height(win)
			)
		)
	end
	local ref_opts = get_ref_win_opts()
	for _, opt in ipairs(COPY_WIN_OPTS) do
		vim.wo[win][opt] = ref_opts[opt]
	end
	vim.api.nvim_set_hl(0, 'KoalaPromptBorder', { fg = '#3f478f' })
	vim.wo[win].winhighlight =
		'Normal:SidekickChat,NormalNC:SidekickChat,EndOfBuffer:EndOfBuffer,SignColumn:SidekickChat,FloatBorder:KoalaPromptBorder,LineNr:SidekickLineNr'
	vim.wo[win].signcolumn = 'no'
	vim.wo[win].winbar = ''
	-- Hybrid numbers (absolute on the cursor line, relative elsewhere)
	vim.wo[win].number = float_conf.line_numbers
	vim.wo[win].relativenumber = float_conf.line_numbers
	if not float_conf.line_numbers then
		vim.wo[win].statuscolumn = ''
	end

	-- Shift left by the number column so the text stays where the TUI prompt text is.
	-- Redraw first: a 'statuscolumn' (e.g. statuscol.nvim) only gets its width on redraw
	vim.cmd.redraw()
	local textoff = vim.fn.getwininfo(win)[1].textoff
	if textoff > 0 then
		win_opts.style = nil
		win_opts.col = win_opts.col - textoff
		win_opts.width = win_opts.width + textoff
		vim.api.nvim_win_set_config(win, win_opts)
	end
	vim.api.nvim_set_current_win(win)
	return win
end

--- Match by sidekick's window var, not buffer filetype, so any buffer shown in the
--- sidekick window still counts.
local function find_sidekick_terminal_win()
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.w[win].sidekick_cli and vim.api.nvim_win_get_config(win).relative == '' then
			return win
		end
	end
end

--- Where focus goes after an edited prompt is sent: the agent's terminal window, or with
--- `ai.focus.after_edit` off, a window that isn't the agent's (falling back to `origin`).
---@param origin integer
---@return integer win, boolean agent whether it's the agent's terminal
local function after_edit_win(origin)
	if M.focus_after_edit() then
		local term_win = find_sidekick_terminal_win()
		if term_win and vim.api.nvim_win_is_valid(term_win) then
			return term_win, true
		end
		return origin, false
	end
	local prev = vim.fn.win_getid(vim.fn.winnr('#'))
	local candidates = { prev, origin }
	vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
	for _, win in ipairs(candidates) do
		if
			win ~= 0
			and vim.api.nvim_win_is_valid(win)
			and not vim.w[win].sidekick_cli
			and vim.api.nvim_win_get_config(win).relative == ''
			and vim.bo[vim.api.nvim_win_get_buf(win)].filetype ~= 'sidekick_koala_prompt'
		then
			return win, false
		end
	end
	return origin, false
end

-- layout direction -> nvim_open_win split side + the dimension it sizes
local SPLIT_DIRECTIONS = {
	bottom = { split = 'below', dim = 'height' },
	top = { split = 'above', dim = 'height' },
	right = { split = 'right', dim = 'width' },
	left = { split = 'left', dim = 'width' },
}

--- Parse a `<dir>-<pct>%` layout into its SPLIT_DIRECTIONS spec and percent.
local function parse_split_layout(layout)
	local dir, pct = layout:match('^(%a+)-(%d+)%%$')
	return dir and SPLIT_DIRECTIONS[dir], tonumber(pct)
end

--- Size of a split: exactly `pct` of `win`'s dimension, or of the screen
--- (clamped to the inline_float minimum) without `win`.
local function split_size(spec, pct, win)
	if win then
		return math.ceil(vim.api['nvim_win_get_' .. spec.dim](win) * pct / 100)
	end
	local float_conf = require('KoalaVim').conf.ai.inline_float
	local screen = spec.dim == 'width' and vim.o.columns or vim.o.lines
	local min = spec.dim == 'width' and float_conf.min_width or float_conf.min_height
	return math.max(min, math.ceil(screen * pct / 100))
end

--- Open a `<dir>-<pct>%` split. With `win`, split that window and size
--- relative to it; otherwise split the current window relative to the screen.
---@param win? integer
local function open_prompt_split(bufid, layout, win)
	local spec, pct = parse_split_layout(layout)
	if not spec then
		return open_prompt_inline_float(bufid)
	end
	-- Sidekick pins its panel (winfixwidth/height); unpin while splitting so the
	-- prompt is carved out of the terminal instead of squashing other windows
	local fix_opt = 'winfix' .. spec.dim
	local fixed = win and vim.wo[win][fix_opt]
	if fixed then
		vim.wo[win][fix_opt] = false
	end
	local prompt_win = vim.api.nvim_open_win(bufid, true, {
		split = spec.split,
		win = win,
		[spec.dim] = split_size(spec, pct, win),
	})
	if fixed then
		vim.wo[win][fix_opt] = true
	end
	-- Remembered so `resize_prompt_win` can re-apply it on VimResized
	vim.w[prompt_win].koala_prompt_split = { layout = layout, term_win = win }
	return prompt_win
end

--- Dock the inline float as an `ai.inline_float.leave_layout` split of the sidekick terminal
--- once focus moves to a non-floating window (pickers opened from the prompt are floats).
local function dock_float_on_leave(win, bufid)
	local layout = require('KoalaVim').conf.ai.inline_float.leave_layout
	local spec, pct = parse_split_layout(layout or 'none')
	if not spec then
		return
	end
	local au
	au = vim.api.nvim_create_autocmd('WinLeave', {
		buffer = bufid,
		callback = function()
			-- Closing the float also fires WinLeave; by the scheduled check it's gone
			vim.schedule(function()
				if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_config(win).relative == '' then
					pcall(vim.api.nvim_del_autocmd, au)
					return
				end
				local cur = vim.api.nvim_get_current_win()
				if cur == win or vim.api.nvim_win_get_config(cur).relative ~= '' then
					return
				end

				local cfg = vim.api.nvim_win_get_config(win)
				local term_win = cfg.relative == 'win' and cfg.win or find_sidekick_terminal_win()
				if term_win and not vim.api.nvim_win_is_valid(term_win) then
					term_win = nil
				end
				local fix_opt = 'winfix' .. spec.dim
				local fixed = term_win and vim.wo[term_win][fix_opt]
				if fixed then
					vim.wo[term_win][fix_opt] = false
				end
				local ok = pcall(vim.api.nvim_win_set_config, win, {
					split = spec.split,
					win = term_win or -1,
					[spec.dim] = split_size(spec, pct, term_win),
				})
				if fixed then
					vim.wo[term_win][fix_opt] = true
				end
				if ok then
					vim.w[win].koala_prompt_split = { layout = layout, term_win = term_win }
					pcall(vim.api.nvim_del_autocmd, au)
				end
			end)
		end,
	})
end

--- One-shot layout override consumed by the next `open_prompt_win` call.
--- Set by `trigger_edit_prompt` so it survives the async `$EDITOR` round-trip.
---@type string?
local _layout_override = nil

--- Halve the sidekick terminal in the preferred `ai.edit_prompt_split` direction if it spans
--- at least `ai.edit_prompt_vsplit_threshold`% of the screen in that dimension, else the other way.
local function open_prompt_auto_split(bufid)
	local term_win = find_sidekick_terminal_win() or vim.api.nvim_get_current_win()
	local ai_conf = require('KoalaVim').conf.ai
	local threshold = ai_conf.edit_prompt_vsplit_threshold
	local vertical
	if ai_conf.edit_prompt_split == 'auto-horizontal' then
		vertical = vim.api.nvim_win_get_height(term_win) * 100 < vim.o.lines * threshold
	else
		vertical = vim.api.nvim_win_get_width(term_win) * 100 >= vim.o.columns * threshold
	end
	return open_prompt_split(bufid, vertical and 'right-50%' or 'bottom-50%', term_win)
end

local function open_prompt_win(bufid)
	local override = _layout_override
	_layout_override = nil
	if override == 'auto-split' then
		return open_prompt_auto_split(bufid)
	end

	local conf = require('KoalaVim').conf
	local layout = conf and conf.ai and conf.ai.edit_prompt_layout
	if not layout or layout == vim.NIL then
		layout = 'inline-float'
	end
	-- The inline float anchors to the agent TUI, which lives in a multiplexer pane with ai.mux.split
	if layout == 'inline-float' and conf.ai.mux.split then
		layout = 'bottom-30%'
	end
	if layout == 'inline-float' then
		local win = open_prompt_inline_float(bufid)
		dock_float_on_leave(win, bufid)
		return win
	end
	return open_prompt_split(bufid, layout)
end

local function open_prompt_buffer(agent, initial_lines, term_win, clear_override, single_line)
	local bufid = vim.api.nvim_create_buf(false, true)

	-- Send content to sidekick CLI when closing the buffer
	vim.api.nvim_create_autocmd('BufWinLeave', {
		buffer = bufid,
		once = true,
		callback = function()
			local lines = vim.api.nvim_buf_get_lines(bufid, 0, -1, false)
			local content = table.concat(lines, single_line and ' ' or '\n')
			M.send_to_sidekick(content, agent, #initial_lines, clear_override)

			local win = M.focus_after_edit() and term_win or after_edit_win(term_win)
			if vim.api.nvim_win_is_valid(win) then
				vim.schedule(function()
					if vim.api.nvim_win_is_valid(win) then
						vim.api.nvim_set_current_win(win)
					end
				end)
			end
		end,
	})

	local win_id = open_prompt_win(bufid)
	vim.api.nvim_buf_set_lines(bufid, 0, -1, false, initial_lines)
	setup_prompt_split(bufid, win_id)

	vim.keymap.set({ 'n', 'i' }, '<M-r>', function()
		require('KoalaVim.utils.ai.history').pick('local')
	end, { buffer = bufid })
end

function M.is_question_active()
	local agent = check_agent()
	if not agent then
		return false
	end
	local handler = QUESTION_TUI_HANDLER[agent]
	if not handler then
		return false
	end
	local get_prompt = GET_PROMPT[agent]()
	local lines = get_prompt()
	local q_lines = handler(lines)
	return q_lines ~= nil
end

--- Opens a split with a temporary buffer for editing a prompt.
--- On closing the buffer, sends its content to sidekick CLI.
function M.edit_prompt()
	local agent = check_agent()
	if not agent then
		return
	end

	local get_prompt = GET_PROMPT[agent]()
	local current_prompt_lines = get_prompt()
	local clear_override
	local single_line

	local question_handler = QUESTION_TUI_HANDLER[agent]
	if question_handler then
		local q_lines, clear = question_handler(current_prompt_lines)
		if q_lines then
			current_prompt_lines = q_lines
			clear_override = clear
			single_line = true
		end
	end

	local term_win = vim.api.nvim_get_current_win()
	open_prompt_buffer(agent, current_prompt_lines, term_win, clear_override, single_line)
end

-- Cursor doesn't support $EDITOR in "Describe how to revise the plan" prompt
local function is_cursor_revise_plan_prompt()
	return M.get_attached_agent() == 'cursor'
		and vim.tbl_contains(
			GET_PROMPT.cursor()(true),
			'Describe how to revise the plan (Enter to submit, Esc to cancel)'
		)
end

---@param opts? { layout?: 'auto-split' } override `ai.edit_prompt_layout` for this prompt
function M.trigger_edit_prompt(opts)
	if M.focus_prompt_win() then
		return
	end
	_layout_override = opts and opts.layout or nil
	-- Cursor doesn't support $EDITOR in question mode
	-- Claude's $EDITOR proxy doesn't work on win32 for unknown reason
	if
		M.is_question_active()
		or (M.get_attached_agent() == 'claude' and vim.fn.has('win32') == 1)
		or is_cursor_revise_plan_prompt()
	then
		M.edit_prompt()
	else
		M.send_editor_key()
	end
end

--- Open the edit-prompt buffer prefilled with arbitrary content.
--- Used by the history picker to "load" a past prompt.
---@param content string
function M.open_prompt_with(content)
	local agent = check_agent()
	if not agent then
		return
	end
	local term_win = vim.api.nvim_get_current_win()
	local lines = vim.split(content, '\n', { plain = true })
	open_prompt_buffer(agent, lines, term_win)
end

--- Send Ctrl+G to trigger $EDITOR.
function M.send_editor_key()
	require('sidekick.cli.state').with(function(state)
		local native, kind = require('KoalaVim.utils.ai.host').native_id(state.session)
		if kind == 'herdr' then
			require('sidekick.util').exec({ 'herdr', 'pane', 'send-keys', native, 'ctrl+g' })
			return
		elseif kind then
			require('KoalaVim.utils.ai.host').send_ctrl_g(native, kind)
			return
		end
		if state.terminal then
			capture_prompt_anchor(tool_agent(state.tool.name))
			local chan = vim.bo[state.terminal.buf].channel
			vim.api.nvim_chan_send(chan, '\x07')
		end
	end, { attach = true })
end

--- Sessions keyed by FIFO path so concurrent `$EDITOR` invocations stay independent.
---@type table<string, { origin_win: integer }>
local editor_file_sessions = {}

--- Unblock the editor proxy. Fire-and-forget: opening a FIFO for write blocks
--- until a reader attaches, so this must not run on the main loop. A vanished
--- FIFO (proxy killed) fails in the child process, not here.
---@param pipe string
local function signal_editor_pipe(pipe)
	if vim.fn.has('win32') == 1 then
		local f = io.open(pipe, 'w')
		if f then
			f:write('done\n')
			f:close()
		end
	else
		pcall(vim.system, { 'sh', '-c', 'echo done > ' .. vim.fn.shellescape(pipe) })
	end
end

-- Marker the editor proxy looks for (as a substring) to exit without waiting on its FIFO
local EDITOR_DONE = '__KOALA_EDITOR_DONE__'
-- Claude usually calls $EDITOR back within tens of ms of our Ctrl-G, but the first call after it
-- starts can come ~11 s late; this is the give-up point (matches agents-bridge's 15 s round trip)
local RETURN_TIMEOUT_MS = 15000
-- herdr key name (same syntax as `herdr agent send-keys <agent> ctrl+c` in herdr's docs)
local HERDR_CTRL_G = 'ctrl+g'

--- Claude Code names its `$EDITOR` temp files `claude-prompt-<uuid>.md`.
---@param file string
---@return boolean
local function is_claude_prompt_file(file)
	return vim.fs.basename(file):match('^claude%-prompt%-') ~= nil
end

---@class KoalaVim.EditorReturnTarget
---@field chan? integer terminal channel of the Neovim window Claude runs in
---@field pane? string herdr pane Claude runs in

---@class KoalaVim.EditorReturn
---@field lines string[]
---@field target? KoalaVim.EditorReturnTarget
---@field timer? uv.uv_timer_t

--- The text waiting for Claude's next `$EDITOR` call. A single slot: with only one
--- return outstanding, the next call is always the one our Ctrl-G caused.
---@type KoalaVim.EditorReturn?
local pending_return = nil
--- Returns from further closed splits, delivered one at a time after the slot frees up.
---@type KoalaVim.EditorReturn[]
local return_queue = {}

local deliver_editor_return

--- Free the slot (and its timer), then deliver the next queued return.
local function release_pending_return()
	local pending = pending_return
	pending_return = nil
	if pending and pending.timer and not pending.timer:is_closing() then
		pending.timer:stop()
		pending.timer:close()
	end
	local nxt = table.remove(return_queue, 1)
	if nxt then
		deliver_editor_return(nxt)
	end
end

--- Claude never took the text: warn and keep it in the unnamed register so it isn't lost.
---@param ret KoalaVim.EditorReturn
local function expire_editor_return(ret)
	vim.fn.setreg('"', ret.lines)
	vim.notify(
		'Claude did not pick up the edited prompt (is a dialog open?). The text is in the unnamed register ("), paste it with p.',
		vim.log.levels.WARN
	)
end

--- Press Ctrl-G in the pane Claude runs in, so it calls `$EDITOR` again.
---@param target? KoalaVim.EditorReturnTarget
---@return boolean sent
local function send_ctrl_g(target)
	if not target then
		return false
	end
	if target.chan then
		return (pcall(vim.api.nvim_chan_send, target.chan, '\x07'))
	end
	if target.pane then
		return require('KoalaVim.utils.ai.host').send_ctrl_g(target.pane)
	end
	return false
end

---@param ret KoalaVim.EditorReturn
deliver_editor_return = function(ret)
	if pending_return then
		table.insert(return_queue, ret)
		return
	end
	pending_return = ret
	if not send_ctrl_g(ret.target) then
		expire_editor_return(ret)
		return release_pending_return()
	end
	ret.timer = assert(vim.uv.new_timer())
	ret.timer:start(
		RETURN_TIMEOUT_MS,
		0,
		vim.schedule_wrap(function()
			-- A newer slot owner means this one was already delivered
			if pending_return == ret then
				expire_editor_return(ret)
				release_pending_return()
			end
		end)
	)
end

--- Return phase: Claude called `$EDITOR` again, so hand it the pending text.
---@param file string
---@return string
local function write_editor_return(file)
	local pending = pending_return --[[@as KoalaVim.EditorReturn]]
	-- 'b': no trailing newline, so Claude's input doesn't gain an empty last line
	local ok, err = pcall(vim.fn.writefile, pending.lines, file, 'b')
	if not ok then
		vim.notify('Failed to write editor file: ' .. tostring(err), vim.log.levels.WARN)
	end
	release_pending_return()
	return EDITOR_DONE
end

--- Where to press Ctrl-G for the edit that is opening now.
---@param agent_pane? string
---@param origin_win integer
---@return KoalaVim.EditorReturnTarget?
local function editor_return_target(agent_pane, origin_win)
	if agent_pane then
		return { pane = agent_pane }
	end
	local function term_chan(win)
		if win and vim.api.nvim_win_is_valid(win) then
			local buf = vim.api.nvim_win_get_buf(win)
			if vim.bo[buf].buftype == 'terminal' then
				return vim.bo[buf].channel
			end
		end
	end
	local chan = term_chan(origin_win) or term_chan(find_sidekick_terminal_win())
	return chan and { chan = chan } or nil
end

local function host_enter_editor(agent_pane)
	return require('KoalaVim.utils.ai.host').enter_editor(agent_pane)
end

local function host_leave_editor(agent_pane, restore_zoom)
	require('KoalaVim.utils.ai.host').leave_editor(agent_pane, restore_zoom)
end

--- Open phase for Claude in an editor pane: the pane edits a scratch copy (Claude reads
--- and may delete `file` once we return), and closing it hands the text back like the
--- split does (`deliver_editor_return`).
---@param file string
---@param agent_pane string
---@return string scratch, fun() on_close
local function claude_scratch(file, agent_pane)
	local ok, lines = pcall(vim.fn.readfile, file)
	if not ok or #lines == 0 then
		lines = { '' }
	end
	local scratch = vim.fn.tempname() .. '-' .. vim.fs.basename(file)
	vim.fn.writefile(lines, scratch)
	return scratch,
		function()
			local read_ok, edited = pcall(vim.fn.readfile, scratch)
			os.remove(scratch)
			if read_ok and #edited == 0 then
				edited = { '' }
			end
			if read_ok and not vim.deep_equal(edited, lines) then
				deliver_editor_return({ lines = edited, target = { pane = agent_pane } })
			end
		end
end

--- Edit `lines` in a prompt split on a scratch buffer (no file behind it), moving focus
--- to this Neovim for the edit and back to the agent afterwards. `on_leave` runs when the
--- split closes, with the edited lines.
---@param lines string[]
---@param agent_pane? string pane/terminal of an agent that lives outside this Neovim
---@param on_leave fun(edited: string[], snapshot: string[], bufid: integer)
---@return integer bufid
local function open_prompt_scratch(lines, agent_pane, on_leave)
	local restore_zoom = host_enter_editor(agent_pane)

	local origin_win = vim.api.nvim_get_current_win()
	local origin_mode = vim.fn.mode()
	local snapshot = lines

	-- The text may be consumed and deleted elsewhere once we return, so the buffer must not be file-backed
	local bufid = vim.api.nvim_create_buf(false, true)
	vim.bo[bufid].bufhidden = 'wipe'
	vim.api.nvim_buf_set_lines(bufid, 0, -1, false, lines)

	vim.schedule(function()
		if vim.api.nvim_win_is_valid(origin_win) then
			vim.api.nvim_set_current_win(origin_win)
		end

		local win_id = open_prompt_win(bufid)
		setup_prompt_split(bufid, win_id)

		vim.api.nvim_create_autocmd('BufWinLeave', {
			buffer = bufid,
			once = true,
			callback = function()
				on_leave(vim.api.nvim_buf_get_lines(bufid, 0, -1, false), snapshot, bufid)

				if agent_pane then
					-- off: stay in this Neovim, leaving the agent's pane as it is
					if M.focus_after_edit() then
						host_leave_editor(agent_pane, restore_zoom)
					end
					return
				end

				local term_win, agent_win = after_edit_win(origin_win)
				if vim.api.nvim_win_is_valid(term_win) then
					vim.schedule(function()
						if vim.api.nvim_win_is_valid(term_win) then
							vim.api.nvim_set_current_win(term_win)
							if agent_win and origin_mode == 't' then
								vim.cmd.startinsert()
							end
						end
					end)
				end
			end,
		})
	end)

	return bufid
end
M.open_prompt_scratch = open_prompt_scratch

--- Open phase for Claude (fallback path, no prompt bridge): edit a scratch copy and
--- return at once, so Claude is released and keeps rendering. The edited text goes back
--- through a second `$EDITOR` call (see `write_editor_return`), triggered by Ctrl-G when
--- the split closes.
---@param file string
---@param agent_pane? string
---@return string
local function open_claude_prompt(file, agent_pane)
	local target = editor_return_target(agent_pane, vim.api.nvim_get_current_win())

	local ok, lines = pcall(vim.fn.readfile, file)
	if not ok or #lines == 0 then
		lines = { '' }
	end

	open_prompt_scratch(lines, agent_pane, function(edited, snapshot)
		if not vim.deep_equal(edited, snapshot) then
			deliver_editor_return({ lines = edited, target = target })
		end
	end)

	return EDITOR_DONE
end

--- Edit `file` in a pane of its own (`ai.mux.editor`) beside the agent, when configured
--- and the agent lives in another pane. `on_close` runs instead of releasing `pipe`.
---@param file string
---@param pipe string
---@param caller_pane? string
---@param on_close? fun()
---@return boolean opened
local function open_pane_editor(file, pipe, caller_pane, on_close)
	local conf = require('KoalaVim').conf
	local mux_editor = conf and conf.ai and conf.ai.mux and conf.ai.mux.editor
	local host = require('KoalaVim.utils.ai.host')
	if not (mux_editor and host.agent_of(caller_pane)) then
		return false
	end
	local kind = host.kind()
	local editor = kind == 'herdr' and require('KoalaVim.utils.ai.mux_editor')
		or kind == 'herdr_app' and require('KoalaVim.utils.ai.app_editor')
	return editor and editor.open(file, pipe, caller_pane, mux_editor, on_close) or false
end
M.open_pane_editor = open_pane_editor

--- The terminal window of a sidekick agent in this tabpage (the bridge presses keys there).
---@return integer? win
function M.sidekick_terminal_win()
	return find_sidekick_terminal_win()
end

local function owned_herdr_session(pane_id)
	for _, state in ipairs(require('sidekick.cli.state').get({ attached = true })) do
		local session = state.session
		if
			session.backend == 'herdr'
			and not session.herdr_embedded
			and session.herdr_token
			and session.herdr_pane_id == pane_id
		then
			return session
		end
	end
	return nil
end

--- Hide an attached Sidekick-owned pane. Other panes keep their Alt+a input.
---@param pane_id string
---@return integer handled
function M.minimize_herdr_pane(pane_id)
	if owned_herdr_session(pane_id) then
		-- Zooming Neovim hides the agent without stopping or detaching it.
		return require('sidekick.util').exec(
			{ 'herdr', 'pane', 'zoom', vim.env.HERDR_PANE_ID, '--on' },
			{ notify = false }
		) and 1 or 0
	end
	return 0
end

--- Open the native editor only for the attached Sidekick-owned agent pane.
---@param pane_id string
---@return integer handled
function M.edit_herdr_pane(pane_id)
	if owned_herdr_session(pane_id) then
		return require('sidekick.util').exec(
			{ 'herdr', 'pane', 'send-keys', pane_id, HERDR_CTRL_G },
			{ notify = false }
		) and 1 or 0
	end
	return 0
end

--- Open a CLI `$EDITOR` temp file in a split and signal `pipe` (FIFO) when
--- the user closes the buffer. Called via `v:lua` from the editor proxy.
--- Returns immediately so the proxy can attach its FIFO reader before any write.
--- Claude temp files use a non-blocking open/return exchange instead (returns the done marker).
---@param file string
---@param pipe string
---@param caller_pane? string pane (herdr) or terminal (herdr-app) the `$EDITOR` call came from
---@return string
function M.open_editor_file(file, pipe, caller_pane)
	local host = require('KoalaVim.utils.ai.host')
	-- An agent in another pane keeps focus there; move it to Neovim's pane and back on close
	local agent_pane = host.agent_of(caller_pane)
	-- Claude: non-blocking two-phase exchange (the FIFO is unused, the proxy exits on the
	-- marker). Wherever the edit happens, the return phase only writes the edited text.
	local claude = is_claude_prompt_file(file)
	if claude and pending_return then
		return write_editor_return(file)
	end

	-- The edit itself: in its own mux pane (`ai.mux.editor`), else in a split of this Neovim
	local edit_file, on_close = file, nil
	if claude and agent_pane then
		edit_file, on_close = claude_scratch(file, agent_pane)
	end
	if open_pane_editor(edit_file, pipe, caller_pane, on_close) then
		return claude and EDITOR_DONE or ''
	end
	if edit_file ~= file then
		os.remove(edit_file)
	end

	if claude then
		return open_claude_prompt(file, agent_pane)
	end

	local restore_zoom = host_enter_editor(agent_pane)

	local origin_win = vim.api.nvim_get_current_win()
	local origin_mode = vim.fn.mode()
	editor_file_sessions[pipe] = { origin_win = origin_win, origin_mode = origin_mode }

	vim.schedule(function()
		local session = editor_file_sessions[pipe]
		if not session then
			return
		end

		if vim.api.nvim_win_is_valid(session.origin_win) then
			vim.api.nvim_set_current_win(session.origin_win)
		end

		local bufid = vim.fn.bufadd(file)
		vim.fn.bufload(bufid)
		local win_id
		if vim.bo.filetype == 'alpha' then
			local dashboard_buf = vim.api.nvim_get_current_buf()
			CLOSE_KOALA_DASHBOARD(true)
			win_id = vim.api.nvim_get_current_win()
			vim.api.nvim_win_set_buf(win_id, bufid)
			if vim.api.nvim_buf_is_valid(dashboard_buf) then
				vim.api.nvim_buf_delete(dashboard_buf, { force = true })
			end
		else
			win_id = open_prompt_win(bufid)
		end
		vim.b[bufid].koala_editor_proxy = true
		setup_prompt_split(bufid, win_id)
		local quit_guard = vim.api.nvim_create_autocmd('QuitPre', {
			buffer = bufid,
			callback = function()
				local wins = require('KoalaVim.utils.windows').get_all_non_floating_wins()
				if #wins ~= 1 or vim.api.nvim_win_get_config(0).relative ~= '' then
					return
				end
				if vim.bo[bufid].modified then
					vim.api.nvim_buf_call(bufid, function()
						vim.cmd.update()
					end)
				end
				-- Let :q/:wq close the prompt, leaving a dashboard window alive.
				local dashboard_win =
					vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, { split = 'above' })
				vim.api.nvim_win_call(dashboard_win, function()
					require('alpha').start(false)
				end)
			end,
		})

		vim.api.nvim_create_autocmd('BufWinLeave', {
			buffer = bufid,
			once = true,
			callback = function()
				editor_file_sessions[pipe] = nil
				vim.api.nvim_del_autocmd(quit_guard)

				if vim.bo[bufid].modified then
					local ok, err = pcall(function()
						vim.api.nvim_buf_call(bufid, function()
							vim.cmd.update()
						end)
					end)
					if not ok then
						vim.notify('Failed to write editor file: ' .. tostring(err), vim.log.levels.WARN)
					end
				end

				signal_editor_pipe(pipe)

				if agent_pane then
					-- off: stay in this Neovim, leaving the agent's pane as it is
					if M.focus_after_edit() then
						host_leave_editor(agent_pane, restore_zoom)
					end
					return
				end

				local term_win, agent_win = after_edit_win(session.origin_win)
				if vim.api.nvim_win_is_valid(term_win) then
					vim.schedule(function()
						if vim.api.nvim_win_is_valid(term_win) then
							vim.api.nvim_set_current_win(term_win)
							if agent_win and session.origin_mode == 't' then
								vim.cmd.startinsert()
							end
						end
					end)
				end
			end,
		})
	end)

	return ''
end

function M.nav_to_prompt(search_char)
	local agent = check_agent()
	if not agent then
		return
	end

	local pattern = PROMPT_PATTERNS[agent]

	local f = function()
		vim.fn.setreg('/', pattern)
		vim.cmd('normal! ' .. search_char)
	end

	if vim.fn.mode() == 't' then
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-\\><C-n>', true, false, true), 'n', false)
		f = vim.schedule_wrap(f)
	end
	f()
end

function M.get_attached_agent()
	-- Check if the current buffer is a sidekick terminal
	local tool = vim.b.sidekick_cli
	if tool then
		return tool_agent(tool.name)
	end

	-- Check if any window in the current tabpage is a sidekick terminal
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		tool = vim.w[win].sidekick_cli
		if tool then
			return tool_agent(tool.name)
		end
	end

	-- Fallback: first attached session
	local states = require('sidekick.cli.state').get({ attached = true })
	if #states > 0 then
		return tool_agent(states[1].tool.name)
	end
end

--- Zoom a sidekick terminal into a dedicated tabpage.
---
--- Problem: when zooming, we create a new tabpage and display the sidekick terminal buffer in it.
--- Any new window created in this tabpage (edit_prompt, neogit, codediff, :new) inherits the
--- sidekick terminal's window-local options (winhighlight, signcolumn, number, etc.) because
--- vim's :split / nvim_open_win always copies window options from the parent window.
---
--- Solutions that didn't work:
--- - nvim_get_option_value(opt, { scope = 'global' }): sidekick pollutes global values
--- - nvim_get_option_info2(opt, {}).default: returns vim builtin defaults, not user config
--- - Anchor window (clean scratch buffer kept at 1 row): worked for style but caused layout
---   issues, dirty buffer visible, and didn't help windows in other tabpages (codediff)
--- - Opening a temp buffer/window before tabnew to get clean context: same inheritance issue
--- - style = "minimal" in nvim_open_win: resets too much and appends to winhighlight
---
--- Current solution: at zoom time, capture window options from a normal editor window in the
--- original tabpage. A WinNew autocmd detects new windows that inherited sidekick's winhighlight
--- (containing 'SidekickChat') and resets their options to the captured reference values.
--- This works across tabpages (codediff) and lets plugins (neogit) override afterwards.
---@param state? sidekick.cli.State
---@param enabled? boolean
function M.zoom_herdr(state, enabled)
	if not state then
		state = require('sidekick.cli.state').get({ attached = true })[1]
	end
	if state and require('KoalaVim.utils.ai.host').native_kind(state.session) then
		return state.session:zoom(enabled)
	end
	return false
end

--- herdr-app: toggles the zoom of this Neovim's own pane. False when it can't.
---@return boolean
function M.zoom_self()
	local ok, app = pcall(require, 'sidekick.cli.session.herdr_app')
	local pane = ok and app.pane_of(vim.env.HC_TERMINAL_ID)
	if not pane then
		return false
	end
	return app.app('pane.zoom', { pane = pane }) ~= nil
end

---@param state? sidekick.cli.State
---@param enabled? boolean
function M.zoom_sidekick(state, enabled)
	state = state or require('sidekick.cli.state').get({ attached = true })[1]
	if state and require('KoalaVim.utils.ai.host').native_kind(state.session) then
		M.zoom_herdr(state, enabled)
		return
	end
	if zoom_tabpage and vim.api.nvim_tabpage_is_valid(zoom_tabpage) then
		if enabled == true then
			return
		end
		-- Unzoom: close the tabpage
		pcall(vim.api.nvim_del_augroup_by_name, 'ZoomSidekickWinNew')
		vim.api.nvim_set_current_tabpage(zoom_tabpage)
		vim.cmd('tabclose')
		-- vim.o.showtabline = 2
		zoom_tabpage = nil
		zoom_ref_opts = nil
		if zoom_orig_win and vim.api.nvim_win_is_valid(zoom_orig_win) then
			vim.api.nvim_set_current_win(zoom_orig_win)
		end
		zoom_orig_win = nil
		return
	end

	local orig_win = vim.api.nvim_get_current_win()
	local termbuf = vim.api.nvim_get_current_buf()

	zoom_ref_opts = get_ref_win_opts()

	vim.cmd('tabnew')
	zoom_tabpage = vim.api.nvim_get_current_tabpage()
	local zoom_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(zoom_win, termbuf)

	-- Copy window options from the original sidekick window
	for _, opt in ipairs(COPY_WIN_OPTS) do
		vim.wo[zoom_win][opt] = vim.wo[orig_win][opt]
	end
	vim.wo[zoom_win].winbar = ''

	-- Reset inherited sidekick options on any new window in the zoom tabpage
	local zoom_augroup = vim.api.nvim_create_augroup('ZoomSidekickWinNew', { clear = true })
	vim.api.nvim_create_autocmd('WinNew', {
		group = zoom_augroup,
		callback = function()
			local new_win = vim.api.nvim_get_current_win()
			-- Skip the sidekick terminal window itself
			if new_win == zoom_win then
				return
			end
			-- Only reset windows that inherited sidekick's winhighlight
			local whl = vim.wo[new_win].winhighlight
			if whl == '' or not whl:find('SidekickChat') then
				return
			end
			for _, opt in ipairs(COPY_WIN_OPTS) do
				vim.wo[new_win][opt] = zoom_ref_opts[opt]
			end
		end,
	})

	-- vim.o.showtabline = 0

	zoom_orig_win = orig_win
end

local HALF_RATIO = 0.5
local MAX_RATIO = 0.95

function M.toggle_max()
	local state = require('sidekick.cli.state').get({ attached = true })[1]
	if state and require('KoalaVim.utils.ai.host').native_kind(state.session) then
		state.session:zoom()
		return
	end
	if vim.bo.filetype ~= 'sidekick_terminal' then
		return
	end

	local cols = vim.o.columns
	local win_width = vim.api.nvim_win_get_width(0)
	local half_width = math.floor(cols * HALF_RATIO)
	local max_width = math.floor(cols * MAX_RATIO)

	-- vim.print({ cols = cols, win_width = win_width, half_width = half_width, max_width = max_width })
	if win_width < half_width or win_width >= max_width then
		vim.api.nvim_win_set_width(0, half_width)
	else
		vim.api.nvim_win_set_width(0, max_width)
	end
end

-- Fast-typing detection: trigger edit_prompt when `count` printable keystrokes
-- land inside a sliding `window_ms` window (i.e. typing speed >= count chars
-- per window_ms). Lower window_ms or higher count = stricter (fewer false
-- triggers on stray key mashing); higher window_ms or lower count = more eager
-- switch. `render_delay_ms` is unrelated to sensitivity — it's the grace
-- period after the last keystroke before we read the terminal buffer, so the
-- CLI has time to render the typed chars into the buffer for get_prompt() to
-- pick up.
local typing_times = {}
local fast_typing_armed = true

function M.setup_fast_typing_detection()
	local conf = require('KoalaVim').conf
	local auto = conf and conf.ai and conf.ai.auto_edit_prompt or {}
	if auto.enabled ~= true then
		return
	end

	local count = auto.count or 8
	local window_ms = auto.window_ms or 650
	local render_delay_ms = auto.render_delay_ms or 80

	vim.on_key(function(_, typed)
		if not fast_typing_armed then
			return
		end
		if vim.bo.filetype ~= 'sidekick_terminal' or vim.fn.mode() ~= 't' then
			if #typing_times > 0 then
				typing_times = {}
			end
			return
		end
		if type(typed) ~= 'string' or #typed ~= 1 then
			typing_times = {}
			return
		end
		local b = typed:byte()
		if b < 32 or b > 126 then
			typing_times = {}
			return
		end

		local now = vim.uv.hrtime() / 1e6
		table.insert(typing_times, now)
		while typing_times[1] and now - typing_times[1] > window_ms do
			table.remove(typing_times, 1)
		end

		if #typing_times >= count then
			typing_times = {}
			fast_typing_armed = false

			-- Block terminal input during the render grace period so in-flight
			-- keystrokes aren't lost between snapshotting the prompt and
			-- opening the edit buffer. Printable chars typed in the meantime
			-- are captured and later inserted into the edit buffer.
			local term_buf = vim.api.nvim_get_current_buf()
			local captured = {}
			local printable = {}
			for bb = 32, 126 do
				printable[#printable + 1] = string.char(bb)
			end
			for _, ch in ipairs(printable) do
				pcall(vim.keymap.set, 't', ch, function()
					captured[#captured + 1] = ch
				end, { buffer = term_buf, silent = true })
			end

			vim.defer_fn(function()
				for _, ch in ipairs(printable) do
					pcall(vim.keymap.del, 't', ch, { buffer = term_buf })
				end
				if vim.bo.filetype == 'sidekick_terminal' then
					M.edit_prompt()
					if #captured > 0 then
						vim.schedule(function()
							vim.api.nvim_put({ table.concat(captured) }, 'c', true, true)
						end)
					end
				end
				fast_typing_armed = true
			end, render_delay_ms)
		end
	end)
end

--- Re-apply the prompt window's layout after the sidekick terminal / screen resized.
--- Splits keep their direction; cursor-anchored floats are left alone.
local function resize_prompt_win()
	local win = find_prompt_win()
	if not win then
		return
	end
	local cfg = vim.api.nvim_win_get_config(win)
	if cfg.relative == 'win' then
		local width, height = inline_float_size(cfg.win, cfg.row, cfg.col)
		pcall(vim.api.nvim_win_set_config, win, {
			relative = 'win',
			win = cfg.win,
			row = cfg.row,
			col = cfg.col,
			width = width,
			height = height,
		})
		return
	end
	local saved = vim.w[win].koala_prompt_split
	if cfg.relative ~= '' or not saved then
		return
	end
	-- The exact window it was split from: it may lack w:sidekick_cli
	local term_win = saved.term_win
	if term_win and not vim.api.nvim_win_is_valid(term_win) then
		return
	end
	local spec, pct = parse_split_layout(saved.layout)
	local get_dim, set_dim = vim.api['nvim_win_get_' .. spec.dim], vim.api['nvim_win_set_' .. spec.dim]
	if not term_win then
		pcall(set_dim, win, split_size(spec, pct, nil))
		return
	end
	-- Re-split the terminal + prompt panel by the rule it opened with. Sizing the
	-- terminal only trades space with the prompt (right/below it), never other windows.
	local panel = get_dim(term_win) + get_dim(win) + 1
	pcall(set_dim, term_win, panel - math.ceil(panel * pct / 100) - 1)
end

--- Keep sidekick split panels at the same screen proportion when nvim is resized.
--- Sidekick sets winfixwidth/winfixheight, so without this the panel keeps its absolute size.
function M.setup_auto_resize()
	local last_columns, last_lines = vim.o.columns, vim.o.lines

	vim.api.nvim_create_autocmd('VimResized', {
		group = vim.api.nvim_create_augroup('KoalaSidekickAutoResize', { clear = true }),
		callback = function()
			local old_columns, old_lines = last_columns, last_lines
			last_columns, last_lines = vim.o.columns, vim.o.lines

			-- Schedule so other VimResized handlers (e.g. half_screen layout) run first
			vim.schedule(function()
				for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
					local floating = vim.api.nvim_win_get_config(win).relative ~= ''
					if vim.w[win].sidekick_cli and not floating then
						if vim.wo[win].winfixheight then
							local height = math.floor(vim.api.nvim_win_get_height(win) * last_lines / old_lines + 0.5)
							pcall(vim.api.nvim_win_set_height, win, math.max(height, 1))
						else
							local width = math.floor(vim.api.nvim_win_get_width(win) * last_columns / old_columns + 0.5)
							pcall(vim.api.nvim_win_set_width, win, math.max(width, 1))
						end
					end
				end
				resize_prompt_win()
			end)
		end,
	})
end

return M
