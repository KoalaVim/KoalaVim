-- KoalaVim as an editor client of agents-bridge (see bridge.lua for the wire).
--
-- The agent's `$EDITOR` is the proxy `bin/sidekick-editor-proxy-gedit`, which hands the call to
-- `agents-bridge editor`. The bridge announces an edit with `editor.open`
-- {text, rev} to the Neovim that subscribed for that agent. We claim the agent, edit the
-- text in the usual place (a pane of its own with `ai.mux.editor`, else a split here)
-- and, on close, put the text in the draft and send `agent.fill`: the bridge then
-- delivers it through the agent's next `$EDITOR` call, instead of the Ctrl-G exchange
-- `general.open_editor_file` runs on its own (that stays as the fallback).
--
-- A prompt buffer in a split is kept in step with the draft the page also edits:
-- `draft.put` when focus leaves it and on `CursorHold` (at most every 2 s),
-- `draft.get` when focus returns, with the buffer replaced in one undo step; if both
-- sides changed, the other side's text opens in a diff split.
local bridge = require('KoalaVim.utils.ai.bridge')
local host = require('KoalaVim.utils.ai.host')
local log = require('KoalaVim.utils.ai.bridge_log').log

local M = {}

-- `CursorHold` writes the draft at most this often
local HOLD_DEBOUNCE_MS = 2000

---@class KoalaVim.BridgeEdit
---@field agent string
---@field opened string text the edit started from
---@field rev integer draft revision this side last saw
---@field synced string buffer text as of the last put/get
---@field bufid? integer prompt buffer (split edits)
---@field conflict? { buf: integer, win: integer }
---@field last_put integer ms
---@field scratch? string file the pane editor edits
---@field on_finished? fun(ok: boolean) the prompt pane: called once the fill is delivered or failed

local edits = {} ---@type table<string, KoalaVim.BridgeEdit>
--- The light edit-prompt pane (`kv --edit-prompt`), when this Neovim is one
local pane = nil ---@type { agent?: string, bufid: integer, edit?: KoalaVim.BridgeEdit, closing?: boolean, ready?: string, done?: string, direct_marker?: string, answered?: boolean }?
-- The last terminal an edit was started from, per agent: where `driver.press` goes
local chans = {} ---@type table<string, integer>
local started = false

local function now()
	return vim.uv.now()
end

---@param v? string
local function set(v)
	return v ~= nil and v ~= '' and v or nil
end

--- An agent's key as `agents-bridge editor` builds it (SPEC 5.2): `herdr:<pane>@<socket>` or
--- `app:<terminal>@<socket>`, the `@scope` left out when the host's socket variable is unset.
---@param kind 'herdr'|'herdr_app'
---@param id string
---@return string
function M.key_of(kind, id)
	if kind == 'herdr' then
		local scope = set(vim.env.HERDR_SOCKET_PATH)
		return 'herdr:' .. id .. (scope and ('@' .. scope) or '')
	end
	local scope = set(vim.env.HC_TERMINAL_SOCKET)
	return 'app:' .. id .. (scope and ('@' .. scope) or '')
end

--- The pane/terminal id inside an agent key.
---@param key string
---@return string? id
function M.id_of(key)
	local rest = key:match('^[^:]+:(.*)$')
	return rest and (rest:match('^([^@]*)') or rest) or nil
end

--- The key of this Neovim's own pane: agents in its `:terminal` buffers inherit it.
---@return string?
function M.own_key()
	local kind, id = host.kind(), host.self_id()
	return kind and id and M.key_of(kind, id) or nil
end

---@param session table
---@return boolean
local function terminal_alive(session)
	if type(session.job) ~= 'number' or session.job <= 0 then
		return false
	end
	if type(session.is_running) == 'function' then
		local ok, running = pcall(session.is_running, session)
		return ok and running and true or false
	end
	return true
end

--- The sidekick agents that run in a `:terminal` of this Neovim, as `nvim:<job>` keys
--- (SPEC 5.1) mapped to their job.
---@return table<string, integer>
local function terminal_agents()
	local agents = {}
	local ok, Terminal = pcall(require, 'sidekick.cli.terminal')
	if ok and type(Terminal.terminals) == 'table' then
		for _, term in pairs(Terminal.terminals) do
			if terminal_alive(term) then
				agents['nvim:' .. term.job] = term.job
			end
		end
	end
	return agents
end

--- The attached sidekick agents that run in a pane of their own.
---@return { key: string, kind: 'herdr'|'herdr_app', id: string }[]
local function pane_agents()
	local agents = {}
	local ok, Session = pcall(require, 'sidekick.cli.session')
	if ok and Session._attached then
		for _, session in pairs(Session._attached) do
			local id, kind = host.native_id(session)
			if id and kind then
				table.insert(agents, { key = M.key_of(kind, id), kind = kind, id = id })
			end
		end
	end
	return agents
end

--- Agents this Neovim hosts: its own `:terminal` agents (by the key of this Neovim's pane, which
--- they inherit, and by `nvim:<job>`) and the attached sidekick agents that run in a pane of
--- their own.
---@return string[]
function M.hosted_agents()
	local agents, seen = {}, {}
	local function add(key)
		if key and not seen[key] then
			seen[key] = true
			table.insert(agents, key)
		end
	end
	add(M.own_key())
	for key in pairs(terminal_agents()) do
		add(key)
	end
	for _, agent in ipairs(pane_agents()) do
		add(agent.key)
	end
	table.sort(agents)
	return agents
end

--- The terminal channel to press keys in for an agent that runs in this Neovim.
---@param agent string
---@return integer?
local function terminal_chan(agent)
	local chan = chans[agent]
	if chan and vim.api.nvim_get_chan_info(chan).id then
		return chan
	end
	local win = require('KoalaVim.utils.ai.general').sidekick_terminal_win()
	if win and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == 'terminal' then
		return vim.bo[vim.api.nvim_win_get_buf(win)].channel
	end
end

-- agents-bridge's abstract keys (SPEC 8.8) as a terminal gets them
local KEYS = { editor = '\x07', enter = '\r' }

-- What `driver.press` reaches, rebuilt by `refresh`: agent key -> how to press in its terminal
local driven = {} ---@type table<string, { kind: 'herdr', id: string } | { kind: 'job', job: integer } | { kind: 'own' }>

--- The agents KoalaVim is the client driver for (SPEC 11.2): the herdr panes sidekick runs agents
--- in (pressed through `host.lua`'s herdr path) and the agents in this Neovim's `:terminal`s (by
--- `nvim:<job>`, and by this Neovim's own pane key, which `$HERDR_PANE_ID` gives them).
--- herdr-app panes are left to the bridge's built-in driver.
---@return table<string, table>
function M.driven_agents()
	local out = {}
	for _, agent in ipairs(pane_agents()) do
		if agent.kind == 'herdr' then
			out[agent.key] = { kind = 'herdr', id = agent.id }
		end
	end
	for key, job in pairs(terminal_agents()) do
		out[key] = { kind = 'job', job = job }
	end
	local own = M.own_key()
	if own then
		out[own] = { kind = 'own' }
	end
	return out
end

--- Answer `driver.press` for the driven agents.
---@param agent string
---@param key string `editor` or `enter`
---@return boolean pressed
---@return string how for the log
local function press(agent, key)
	local target = driven[agent]
	if not target or not KEYS[key] then
		return false, target and 'unknown key' or 'agent not driven'
	end
	if target.kind == 'herdr' then
		return host.press(target.id, key, 'herdr'), 'herdr send-keys pane ' .. target.id
	end
	local chan = target.kind == 'job' and target.job or terminal_chan(agent)
	return chan ~= nil and (pcall(vim.api.nvim_chan_send, chan, KEYS[key])), 'chansend ' .. tostring(chan)
end

--- Subscribe for the agents this Neovim hosts, and register as the driver for the driven ones.
--- Called as sidekick starts and stops agents, and after each (re)connect.
function M.refresh()
	if not bridge.connected() then
		return
	end
	bridge.set_subscriptions(M.hosted_agents())
	driven = M.driven_agents()
	local keys = vim.tbl_keys(driven)
	table.sort(keys)
	bridge.set_driver(keys, press)
end

---@param edit KoalaVim.BridgeEdit
---@return string
local function buffer_text(edit)
	return table.concat(vim.api.nvim_buf_get_lines(edit.bufid, 0, -1, false), '\n')
end

---@param edit KoalaVim.BridgeEdit
local function live(edit)
	return edit.bufid ~= nil and vim.api.nvim_buf_is_valid(edit.bufid)
end

--- Replace the prompt buffer's text as one undo step.
---@param edit KoalaVim.BridgeEdit
---@param text string
---@param rev integer
local function replace(edit, text, rev)
	vim.api.nvim_buf_call(edit.bufid, function()
		-- a new undo block, so the replacement doesn't join an earlier edit
		vim.cmd('let &undolevels = &undolevels')
		vim.api.nvim_buf_set_lines(edit.bufid, 0, -1, false, vim.split(text, '\n', { plain = true }))
	end)
	edit.synced, edit.rev = text, rev
end

--- Both sides changed: show the other side's text beside the buffer. Closing the diff
--- keeps the buffer's text, which then goes out as the newer revision.
---@param edit KoalaVim.BridgeEdit
---@param remote { text: string, rev: integer }
local function conflict(edit, remote)
	if edit.conflict then
		return
	end
	local win = vim.fn.bufwinid(edit.bufid)
	if win == -1 then
		return -- shown again on the next focus
	end
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = 'wipe'
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(remote.text, '\n', { plain = true }))
	vim.api.nvim_buf_set_name(buf, 'prompt draft (other side) #' .. buf)
	local rwin = vim.api.nvim_open_win(buf, false, { split = 'right', win = win })
	for _, w in ipairs({ win, rwin }) do
		vim.api.nvim_win_call(w, function()
			vim.cmd.diffthis()
		end)
	end
	edit.conflict = { buf = buf, win = rwin }
	vim.api.nvim_create_autocmd('BufWinLeave', {
		buffer = buf,
		once = true,
		callback = function()
			edit.conflict = nil
			edit.rev = remote.rev -- what we keep is newer than that revision
			if vim.api.nvim_win_is_valid(win) then
				vim.api.nvim_win_call(win, function()
					vim.cmd.diffoff()
				end)
			end
		end,
	})
	vim.notify(
		'The prompt changed elsewhere too: the other side is in the diff split. Take hunks with `do`, close it to keep this text.',
		vim.log.levels.WARN
	)
end

--- Write the buffer to the draft when it differs from what was last synced.
---@param edit KoalaVim.BridgeEdit
function M.put(edit)
	if not live(edit) or edit.conflict then
		return
	end
	local text = buffer_text(edit)
	if text == edit.synced then
		return
	end
	edit.last_put = now()
	bridge.draft_put(edit.agent, text, edit.rev, false, function(res)
		if res.ok then
			edit.synced = text
			edit.rev = res.result.rev or edit.rev
		elseif bridge.is_conflict(res) and live(edit) then
			conflict(edit, res.error.data)
		end
	end)
end

--- Read the draft and bring the buffer up to it.
---@param edit KoalaVim.BridgeEdit
---@param done? fun()
function M.get(edit, done)
	if not live(edit) or edit.conflict then
		return done and done()
	end
	bridge.draft_get(edit.agent, function(res)
		if res.ok and live(edit) and not edit.conflict then
			local draft = res.result
			local text = buffer_text(edit)
			if draft.rev ~= edit.rev then
				if draft.text == text then
					edit.synced, edit.rev = text, draft.rev
				elseif text == edit.synced then
					replace(edit, draft.text, draft.rev)
				else
					conflict(edit, draft)
				end
			end
		end
		if done then
			done()
		end
	end)
end

---@param edit KoalaVim.BridgeEdit
local function attach_sync(edit)
	local group = vim.api.nvim_create_augroup('KoalaBridgeSync' .. edit.bufid, { clear = true })
	local function on(events, fn, buffer)
		vim.api.nvim_create_autocmd(events, { group = group, buffer = buffer, callback = fn })
	end
	on({ 'BufLeave', 'WinLeave' }, function()
		M.put(edit)
	end, edit.bufid)
	on('BufEnter', function()
		M.get(edit)
	end, edit.bufid)
	on({ 'CursorHold', 'CursorHoldI' }, function()
		if now() - edit.last_put >= HOLD_DEBOUNCE_MS then
			M.put(edit)
		end
	end, edit.bufid)
	-- focus events belong to the whole editor, not a buffer
	on('FocusLost', function()
		if vim.api.nvim_get_current_buf() == edit.bufid then
			M.put(edit)
		end
	end)
	on('FocusGained', function()
		if vim.api.nvim_get_current_buf() == edit.bufid then
			M.get(edit)
		end
	end)
	vim.api.nvim_create_autocmd('BufWipeout', {
		buffer = edit.bufid,
		once = true,
		callback = function()
			pcall(vim.api.nvim_del_augroup_by_id, group)
		end,
	})
end

--- The edit is over: let go of the agent and hand a changed text to the bridge.
---@param edit KoalaVim.BridgeEdit
---@param text string
local function finish(edit, text)
	if edits[edit.agent] ~= edit then
		return
	end
	edits[edit.agent] = nil
	if edit.scratch then
		os.remove(edit.scratch)
	end
	local on_finished = edit.on_finished
	if text == edit.opened then
		bridge.release(edit.agent, on_finished and function()
			on_finished(true)
		end)
		log('edit closed agent=%s unchanged (%d chars): nothing sent', edit.agent, #text)
		return
	end
	bridge.release(edit.agent)
	log('edit closed agent=%s changed (%d -> %d chars): draft.put then agent.fill', edit.agent, #edit.opened, #text)
	-- The edit is the person's latest word: it wins over a draft changed meanwhile (that one
	-- stays in the history), and the page sees it. The box gets it through the fill.
	bridge.draft_put(edit.agent, text, edit.rev, true, function()
		bridge.fill(edit.agent, text, function(res)
			log('agent.fill agent=%s result: %s', edit.agent, res.ok and 'ok' or ('error ' .. tostring(res.error and res.error.code)))
			if not res.ok then
				vim.fn.setreg('"', vim.split(text, '\n', { plain = true }))
				vim.notify(
					('The agent did not take the edited prompt (%s). The text is in the unnamed register ("), paste it with p.'):format(
						res.error and res.error.message or 'unknown'
					),
					vim.log.levels.WARN
				)
			end
			if on_finished then
				on_finished(res.ok)
			end
		end)
	end)
end

---@param edit KoalaVim.BridgeEdit
local function focus(edit)
	if not live(edit) then
		return
	end
	local win = vim.fn.bufwinid(edit.bufid)
	if win ~= -1 then
		vim.api.nvim_set_current_win(win)
	end
	M.get(edit)
end

--- `editor.open`: the agent's person asked for the editor.
---@param agent string
---@param data { text?: string, rev?: integer }
function M.on_editor_open(agent, data)
	local held = edits[agent]
	local text = data.text or ''
	log(
		'editor.open received agent=%s text=%d chars rev=%s%s',
		agent,
		#text,
		tostring(data.rev),
		held and (held.scratch and ' (pane editor already open: stale-pane refresh)' or ' (split already open: refocus)') or ''
	)
	if held then
		-- Already editing this agent's prompt here: the bridge refreshed the draft, show it. A split
		-- buffer follows the draft by itself (`focus` -> `get`). A pane editor edits a file of its
		-- own, so it would keep the text it was opened with: hand it the agent's current text, unless
		-- the person already saved an edit there (that one wins, as on close).
		if held.scratch and text ~= held.opened then
			local ok, saved = pcall(vim.fn.readfile, held.scratch, 'b')
			if ok and table.concat(saved, '\n') == held.opened then
				vim.fn.writefile(vim.split(text, '\n', { plain = true }), held.scratch, 'b')
				held.opened, held.rev = text, data.rev or held.rev
				log('pane editor file refreshed for agent=%s (%d chars)', agent, #text)
			end
		end
		return focus(held)
	end
	local general = require('KoalaVim.utils.ai.general')
	local lines = vim.split(text, '\n', { plain = true })
	local edit = { agent = agent, opened = text, rev = data.rev or 0, synced = text, last_put = 0 } ---@type KoalaVim.BridgeEdit
	edits[agent] = edit
	bridge.claim(agent)

	local caller = M.id_of(agent)
	local agent_pane = host.agent_of(caller)
	if agent_pane then
		local scratch = vim.fn.tempname() .. '-prompt.md'
		vim.fn.writefile(lines, scratch, 'b')
		edit.scratch = scratch
		local opened = general.open_pane_editor(scratch, scratch .. '.fifo', caller, function()
			local ok, edited = pcall(vim.fn.readfile, scratch)
			finish(edit, ok and table.concat(edited, '\n') or edit.opened)
		end)
		log('pane editor %s for agent=%s', opened and 'opened' or 'not opened, falling back to a split', agent)
		if opened then
			return
		end
		os.remove(scratch)
		edit.scratch = nil
	end

	-- A split in this Neovim; remember the terminal to press keys in when the agent lives here
	local cur = vim.api.nvim_get_current_buf()
	if vim.bo[cur].buftype == 'terminal' then
		chans[agent] = vim.bo[cur].channel
	end
	log('prompt split opened for agent=%s', agent)
	edit.bufid = general.open_prompt_scratch(lines, agent_pane, function(edited)
		finish(edit, table.concat(edited, '\n'))
	end)
	attach_sync(edit)
end

--- `editor.released`: another client took the agent. This edit goes on; its result still wins.
---@param agent string
function M.on_released(agent)
	if edits[agent] then
		vim.notify('Another editor claimed this agent; this prompt still goes out when it closes.', vim.log.levels.INFO)
	end
end

--- `expired`: a text the bridge could not deliver. Keep it, like the Ctrl-G exchange did.
---@param _ string
---@param data { text?: string }
function M.on_expired(_, data)
	if data.text then
		vim.fn.setreg('"', vim.split(data.text, '\n', { plain = true }))
		vim.notify(
			'The agent did not pick up the edited prompt (is a dialog open?). The text is in the unnamed register ("), paste it with p.',
			vim.log.levels.WARN
		)
	end
end

---@return KoalaVim.BridgeEdit? the edit open for the agent
function M.edit_of(agent)
	return edits[agent]
end

--- Connect to agents-bridge and take part. Only where an agent can reach this Neovim through
--- a pane host (herdr or herdr-app), unless `opts.force`; never when opted out with
--- `KOALA_EDITOR_NO_BRIDGE`.
---@param opts? { force?: boolean, state_dir?: string, name?: string, autostart?: boolean }
function M.setup(opts)
	opts = opts or {}
	if started then
		return
	end
	local off = vim.env.KOALA_EDITOR_NO_BRIDGE
	if not opts.force and ((off and off ~= '' and off ~= '0') or not host.kind()) then
		return
	end
	started = true
	bridge.on('editor.open', M.on_editor_open)
	bridge.on('editor.released', M.on_released)
	bridge.on('expired', M.on_expired)
	bridge.on_state(function(connected)
		if connected then
			M.refresh()
		end
	end)
	local group = vim.api.nvim_create_augroup('KoalaBridgeAgents', { clear = true })
	vim.api.nvim_create_autocmd('User', {
		group = group,
		pattern = { 'SidekickCliAttach', 'SidekickCliDetach' },
		callback = vim.schedule_wrap(M.refresh),
	})
	-- an agent in a `:terminal` starts and ends with its job
	vim.api.nvim_create_autocmd({ 'TermOpen', 'TermClose' }, { group = group, callback = vim.schedule_wrap(M.refresh) })
	bridge.start({ state_dir = opts.state_dir, name = opts.name, autostart = opts.autostart })
end

-- The light prompt pane (`kv --edit-prompt`) ---------------------------------------------------
--
-- `kv --edit-prompt --pane <file>` starts this Neovim in `KOALA_MODE=edit-prompt` in a pane split
-- off the agent's (or in place). The prompt file is the current buffer. Two ways it ends:
--
-- * direct (no bridge, or the bridge hand-off did not work out): a plain `$EDITOR`. Closing writes
--   the buffer to the file, and `kv` reports the exit to the agent.
-- * on the bridge (`KOALA_EDIT_PROMPT_AGENT` is set): join as an editor client for that one agent,
--   register as its driver where the bridge has no built-in one (herdr), and write `ready` to the
--   `KOALA_EDIT_PROMPT_READY` FIFO. `kv` then asks the bridge again, which routes the prompt to this
--   client as `editor.open` and releases the agent. The text shown follows the draft the web composer
--   also edits (the same sync as a prompt split), and closing it sends `agent.fill`, then quits.

pane = nil

local ask_for_edit

--- Write one line to a FIFO without ever blocking on it: nobody reading is fine.
---@param fifo? string
---@param line string
local function signal(fifo, line)
	if not fifo then
		return
	end
	local fd = vim.uv.fs_open(fifo, vim.uv.constants.O_WRONLY + vim.uv.constants.O_NONBLOCK, 438)
	if fd then
		vim.uv.fs_write(fd, line .. '\n')
		vim.uv.fs_close(fd)
	end
end

---@return boolean
local function direct_requested()
	return pane ~= nil and pane.direct_marker ~= nil and vim.uv.fs_stat(pane.direct_marker) ~= nil
end

--- `editor.open` in the prompt pane: the buffer becomes the bridge's edit.
---@param agent string
---@param data { text?: string, rev?: integer }
function M.on_prompt_pane_open(agent, data)
	if not pane or agent ~= pane.agent or not vim.api.nvim_buf_is_valid(pane.bufid) then
		return
	end
	local text = data.text or ''
	log('editor.open received in the prompt pane agent=%s text=%d chars rev=%s', agent, #text, tostring(data.rev))
	if pane.edit then
		return focus(pane.edit)
	end
	local edit = { agent = agent, opened = text, rev = data.rev or 0, synced = text, last_put = 0, bufid = pane.bufid } ---@type KoalaVim.BridgeEdit
	edits[agent] = edit
	pane.edit = edit
	bridge.claim(agent)
	if buffer_text(edit) ~= text then
		replace(edit, text, edit.rev)
	end
	-- `:w` is a sync here, not a write of the file: the prompt goes back through the bridge
	vim.bo[pane.bufid].buftype = 'acwrite'
	vim.bo[pane.bufid].modified = false
	vim.api.nvim_create_autocmd('BufWriteCmd', {
		buffer = pane.bufid,
		callback = function()
			vim.bo[pane.bufid].modified = false
			M.put(edit)
		end,
	})
	attach_sync(edit)
end

--- The window shown while the closed prompt goes to the agent.
---@param lines string[]
---@return integer buf
local function status_window(lines)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = 'wipe'
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.cmd('botright split')
	vim.api.nvim_win_set_buf(0, buf)
	return buf
end

--- `:q`, `:wq`, `ZZ` in a bridge edit: send the text, quit once the bridge reports the fill. Quitting
--- is held off with a status window, so the process lives until the fill is delivered or failed.
local function on_quit()
	if not pane or pane.closing then
		return
	end
	local edit = pane.edit
	local buf = vim.api.nvim_get_current_buf()
	if not edit then
		-- direct: closing keeps the text (`:cq` is the way out without it)
		if buf == pane.bufid and vim.bo[buf].modified then
			pcall(vim.cmd, 'silent! write')
		end
		return
	end
	if buf ~= edit.bufid or not live(edit) then
		return
	end
	pane.closing = true
	vim.bo[edit.bufid].modified = false
	local text = buffer_text(edit)
	status_window({ 'Sending the prompt to the agent...' })
	edit.on_finished = function(ok)
		if ok then
			log('prompt pane done agent=%s: quitting', edit.agent)
			return vim.cmd('qa!')
		end
		-- not delivered: keep the pane, with the text, so it is not lost
		pane.closing, pane.edit = false, nil
		vim.cmd('only')
		vim.api.nvim_win_set_buf(0, edit.bufid)
	end
	finish(edit, text)
end

--- `kv` returned to the agent at once (`KOALA_EDIT_PROMPT_ASK`, the bridge's `editor` command):
--- run it now for the agent on our copy of the prompt, so the bridge sends this pane the edit
--- (`editor.open`, with the draft-or-box text). If that fails, edit the copy as the agent's
--- prompt anyway: closing still sends it with `agent.fill`.
ask_for_edit = function()
	local ask = set(vim.env.KOALA_EDIT_PROMPT_ASK)
	if not ask or not pane or pane.edit then
		return
	end
	local file = vim.api.nvim_buf_get_name(pane.bufid)
	local agent = pane.agent
	local t0 = vim.uv.hrtime()
	vim.system(
		{ 'sh', '-c', ask .. ' "$@"', 'sh', file },
		{ env = { AGENTS_BRIDGE_AGENT = agent, AGENTS_BRIDGE_FALLBACK_EDITOR = 'false' }, stdin = false },
		vim.schedule_wrap(function(out)
			log('prompt pane asked the bridge for the edit agent=%s: exit %d in %d ms', agent, out.code, (vim.uv.hrtime() - t0) / 1e6)
			-- `opened` (exit 0): the bridge sent editor.open first, on the other connection; give it
			-- a moment to land before editing the copy on our own
			vim.defer_fn(function()
				if pane and not pane.edit and vim.api.nvim_buf_is_valid(pane.bufid) then
					log('prompt pane: no editor.open from the bridge; editing the copy as the prompt')
					local text = table.concat(vim.api.nvim_buf_get_lines(pane.bufid, 0, -1, false), '\n')
					M.on_prompt_pane_open(agent, { text = text })
				end
			end, out.code == 0 and 500 or 0)
		end)
	)
end

--- Join the bridge for the pane's agent, then tell `kv` (`ready`).
local function join_bridge()
	local agent = pane.agent
	if direct_requested() then
		log('prompt pane: kv asked for direct editing; not joining the bridge')
		return bridge.stop()
	end
	bridge.set_subscriptions({ agent })
	-- herdr has no built-in driver: be this agent's, so the bridge can press Ctrl-G for the fill
	local kind = agent:match('^([^:]+):')
	driven = {}
	if kind == 'herdr' then
		driven[agent] = { kind = 'herdr', id = M.id_of(agent) }
	end
	bridge.set_driver(vim.tbl_keys(driven), press)
	-- the bridge handles a connection's requests in order: the answer means subscribe and
	-- driver.register above are in place
	bridge.request('agent.ops', { agent = agent }, function(res)
		log('prompt pane joined the bridge agent=%s (agent.ops %s): ready', agent, res.ok and 'ok' or 'failed')
		pane.answered = true
		signal(pane.ready, 'ready')
		ask_for_edit()
	end)
end

--- Start the prompt pane on the current buffer. `opts` default to the `KOALA_EDIT_PROMPT_*`
--- variables `kv` sets.
---@param opts? { agent?: string, ready?: string, done?: string, state_dir?: string, name?: string, connect_timeout_ms?: integer }
function M.setup_prompt_pane(opts)
	opts = opts or {}
	if pane then
		return
	end
	local done = opts.done or set(vim.env.KOALA_EDIT_PROMPT_DONE)
	pane = {
		agent = opts.agent or set(vim.env.KOALA_EDIT_PROMPT_AGENT),
		bufid = vim.api.nvim_get_current_buf(),
		ready = opts.ready or set(vim.env.KOALA_EDIT_PROMPT_READY),
		done = done,
		direct_marker = done and vim.fs.joinpath(vim.fs.dirname(done), 'direct') or nil,
	}
	local group = vim.api.nvim_create_augroup('KoalaPromptPane', { clear = true })
	vim.api.nvim_create_autocmd('QuitPre', { group = group, callback = on_quit })
	-- killed or `:cq`: let go of the agent, the bridge drops the claim anyway when we disconnect
	vim.api.nvim_create_autocmd('VimLeavePre', {
		group = group,
		callback = function()
			if pane.edit and edits[pane.edit.agent] then
				bridge.release(pane.edit.agent)
			end
		end,
	})
	if not pane.agent then
		return
	end

	bridge.on('editor.open', M.on_prompt_pane_open)
	bridge.on('editor.released', M.on_released)
	bridge.on('expired', M.on_expired)
	bridge.on_state(function(connected)
		if connected and not pane.answered then
			join_bridge()
		end
	end)
	bridge.start({ state_dir = opts.state_dir, name = opts.name or ('koalavim edit-prompt pid=' .. vim.fn.getpid()), autostart = false })

	-- no bridge to join: say so, `kv` stops waiting for `ready`
	if not bridge.wanted() then
		log('prompt pane: no bridge.json; editing directly')
		signal(pane.ready, 'nobridge')
	end
	vim.defer_fn(function()
		if not pane.answered and not bridge.connected() then
			log('prompt pane: not connected to the bridge; editing directly')
			signal(pane.ready, 'nobridge')
		end
	end, opts.connect_timeout_ms or 3000)
	-- `kv` gave up on the hand-off and waits for the file: leave the bridge, so a later Ctrl-G
	-- is not routed to a pane that edits the file
	local poll = assert(vim.uv.new_timer())
	poll:start(
		300,
		300,
		vim.schedule_wrap(function()
			if pane.edit or not direct_requested() then
				if pane.edit then
					poll:stop()
					poll:close()
				end
				return
			end
			poll:stop()
			poll:close()
			log('prompt pane: kv asked for direct editing; leaving the bridge')
			bridge.set_subscriptions({})
			bridge.stop()
		end)
	)
end

---@return boolean
function M.prompt_pane_active()
	return pane ~= nil and pane.edit ~= nil
end

return M
