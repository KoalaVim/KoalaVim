-- What the herdr desktop app (herdr-app) shows about this Neovim: codediff review
-- progress as terminal labels, and the title of an agent running in a :terminal.
-- Agent status (OSC 7501) forwarding is herdr-nvim-nav's (see plugins/editor.lua).
local M = {}

-- codediff review progress -> labels on this herdr-core terminal (codediff.left /
-- codediff.total), which the herdr-app sidebar shows on the agent row. Sums every
-- open review tab.
function M.codediff_review_labels()
	local terminal = vim.env.HC_TERMINAL_ID
	if not terminal or terminal == '' or vim.fn.executable('hc') == 0 then
		return
	end
	local sent, timer = nil, nil

	local function counts()
		local ok, session = pcall(require, 'codediff.ui.lifecycle.session')
		if not ok then
			return nil
		end
		local left, total, any = 0, 0, false
		for _, diff in pairs(session.get_active_diffs()) do
			local tree = diff.explorer and diff.explorer.review_ctx and diff.explorer.tree
			for _, root in ipairs(tree and tree:get_nodes() or {}) do
				local review = root.data and root.data.review
				if review then
					any = true
					total = total + review.total
					left = left + review.total - review.viewed
				end
			end
		end
		return any and { left = left, total = total } or nil
	end

	local function push()
		local c = counts()
		local key = c and (c.left .. '/' .. c.total) or ''
		if key == sent then
			return
		end
		sent = key
		local args = c and { 'codediff.left=' .. c.left, 'codediff.total=' .. c.total }
			or { 'codediff.left=', 'codediff.total=' }
		vim.system(vim.list_extend({ 'hc', 'label', terminal }, args), { text = true })
	end

	-- The tree fills in asynchronously and refreshes on its own: poll while a diff is open.
	local function watch()
		if timer then
			return
		end
		timer = vim.uv.new_timer()
		timer:start(
			200,
			1000,
			vim.schedule_wrap(function()
				push()
				local ok, session = pcall(require, 'codediff.ui.lifecycle.session')
				if (not ok or next(session.get_active_diffs()) == nil) and timer then
					timer:stop()
					timer:close()
					timer = nil
				end
			end)
		)
	end

	local group = vim.api.nvim_create_augroup('KoalaCodediffHerdr', { clear = true })
	vim.api.nvim_create_autocmd('User', { group = group, pattern = 'CodeDiffOpen', callback = watch })
	vim.api.nvim_create_autocmd('User', {
		group = group,
		pattern = { 'CodeDiffViewedChange', 'CodeDiffClose' },
		callback = function()
			vim.schedule(push)
		end,
	})
	vim.api.nvim_create_autocmd('VimLeavePre', {
		group = group,
		callback = function()
			if sent and sent ~= '' then
				vim.system({ 'hc', 'label', terminal, 'codediff.left=', 'codediff.total=' }):wait(500)
			end
		end,
	})
end

-- An agent's :terminal keeps its title (OSC 0/2) in b:term_title, and Neovim only
-- redraws the outer title for the focused buffer. Forward the agent's title (Claude
-- Code's session title) to the outer terminal so herdr-app names the tab after it,
-- whichever buffer has focus.
function M.forward_agent_title()
	if not vim.env.HC_TERMINAL_ID or vim.env.HC_TERMINAL_ID == '' or not vim.api.nvim_ui_send then
		return
	end
	local sent = nil

	-- The agent's terminal: one that reported OSC 7501 status, else the current one.
	local function agent_title()
		local fallback = nil
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == 'terminal' then
				local title = vim.b[buf].term_title
				if vim.b[buf].herdr_7501 then
					return title
				end
				if buf == vim.api.nvim_get_current_buf() then
					fallback = title
				end
			end
		end
		return fallback
	end

	local function send(title)
		-- OSC 2 cannot carry control characters.
		title = (title or ''):gsub('%c', ' ')
		if title == sent then
			return
		end
		sent = title
		vim.api.nvim_ui_send('\27]2;' .. title .. '\27\\')
	end

	local timer = vim.uv.new_timer()
	timer:start(
		500,
		1000,
		vim.schedule_wrap(function()
			local title = agent_title()
			-- A terminal's default title is its term:// name: not the agent's.
			if title and not title:find('^term://') then
				send(title)
			end
		end)
	)

	vim.api.nvim_create_autocmd('VimLeavePre', {
		group = vim.api.nvim_create_augroup('KoalaAgentTitleHerdr', { clear = true }),
		callback = function()
			timer:stop()
			if sent and sent ~= '' then
				send('')
			end
		end,
	})
end

function M.setup()
	M.codediff_review_labels()
	M.forward_agent_title()
end

return M
