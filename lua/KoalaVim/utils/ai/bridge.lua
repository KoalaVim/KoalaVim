-- Client for agents-bridge (protocol 1.0; its SPEC.md is the source of truth, section numbers
-- below refer to it).
--
-- Newline-delimited JSON over loopback TCP: `{t='req',id,op,args}`, `{t='res',id,ok,result|error}`
-- and `{t='evt',ev,agent,data}`. This module is the transport and the protocol calls only
-- (hello, subscribe, claim, draft, fill, driver); what to do with `editor.open` and the
-- open prompt buffers lives in `KoalaVim.utils.ai.bridge_editor`.
--
-- Discovery (4.1, 4.3): `bridge.json` in the bridge's state dir holds the port and token. The
-- connection is optional: when no bridge is running, requests fail with `unavailable` and a
-- reconnect is retried with a backoff, re-reading `bridge.json` every time (4.6). The first time
-- no live bridge is found, `agents-bridge serve --detach` is run once per Neovim session when the
-- binary is on `PATH` (4.4).
local blog = require('KoalaVim.utils.ai.bridge_log')
local log, log_once = blog.log, blog.log_once

local M = {}

local PROTOCOL = { major = 1, minor = 0 }
local MIN_BACKOFF, MAX_BACKOFF = 200, 5000
-- How long a request waits for its reply before it fails
local REQUEST_TIMEOUT_MS = 10000
-- `agent.*` ops can take the editor path: the bridge answers after the key press (~5 s) and its
-- round-trip timer (15 s, SPEC 10.1), so they wait longer
local AGENT_REQUEST_TIMEOUT_MS = 30000

local state = {
	dir = nil, ---@type string? state dir override (tests)
	name = nil, ---@type string?
	autostart = true,
	started_bridge = false, -- `serve --detach` was run by this Neovim
	tcp = nil, ---@type uv.uv_tcp_t?
	connected = false, -- hello answered
	connecting = false,
	enabled = false,
	backoff = MIN_BACKOFF,
	timer = nil, ---@type uv.uv_timer_t?
	next_id = 0,
	waiting = {}, ---@type table<integer, { cb: fun(res: table), timer: uv.uv_timer_t }>
	subscribed = {}, ---@type table<string, true>
	claims = {}, ---@type table<string, true>
	driver_agents = nil, ---@type string[]?
	driver_sent = false, -- driver.register went out on this connection
	driver = nil, ---@type (fun(agent: string, key: string): boolean)?
	handlers = {}, ---@type table<string, fun(agent: string, data: table)[]>
	on_state = {}, ---@type fun(connected: boolean)[]
	fails = 0, -- attempts since the last hello that did not get through
	up_at = nil, ---@type integer? hrtime of the last hello
	last_port = nil, ---@type integer?
}

local function ms_since(t0)
	return math.floor((vim.uv.hrtime() - t0) / 1e6)
end

--- The bridge's state dir (4.1): `$AGENTS_BRIDGE_DIR`, else the platform default.
---@return string
function M.state_dir()
	if state.dir then
		return state.dir
	end
	local env = vim.env.AGENTS_BRIDGE_DIR
	if env and env ~= '' then
		return env
	end
	local sysname = vim.uv.os_uname().sysname
	local home = vim.uv.os_homedir()
	if sysname == 'Darwin' then
		return vim.fs.joinpath(home, 'Library', 'Application Support', 'agents-bridge')
	elseif sysname:match('^Windows') then
		local base = vim.env.LOCALAPPDATA
		return vim.fs.joinpath(base and base ~= '' and base or vim.fs.joinpath(home, 'AppData', 'Local'), 'agents-bridge')
	end
	local xdg = vim.env.XDG_STATE_HOME
	return vim.fs.joinpath(xdg and xdg ~= '' and xdg or vim.fs.joinpath(home, '.local', 'state'), 'agents-bridge')
end

--- The discovery file `bridge.json` (4.3), when it is there and has a port and token.
---@return { port: integer, token: string, editor?: string, pid?: integer }?
function M.info()
	local f = io.open(vim.fs.joinpath(M.state_dir(), 'bridge.json'), 'r')
	if not f then
		return nil
	end
	local raw = f:read('*a')
	f:close()
	local ok, info = pcall(vim.json.decode, raw)
	if ok and type(info) == 'table' and type(info.port) == 'number' and type(info.token) == 'string' then
		return info
	end
end

--- The `$EDITOR` value of the running bridge, `<path to agents-bridge> editor` (10.6).
---@return string?
function M.editor_cmd()
	local info = M.info()
	return info and type(info.editor) == 'string' and info.editor ~= '' and info.editor or nil
end

--- Where the editor pane opens: `editor_pane` of `bridge.json` (agents-bridge's `editor-pane-config`).
--- Defaults, for a bridge that is not running, has no such section, or has invalid fields: `right`
--- and `0.5` (the new pane's share of the pane it splits).
---@return { direction: 'right'|'down', size: number }
function M.editor_pane()
	local pane = { direction = 'right', size = 0.5 }
	local info = M.info()
	local section = info and info.editor_pane
	if type(section) ~= 'table' then
		return pane
	end
	if section.direction == 'right' or section.direction == 'down' then
		pane.direction = section.direction
	end
	if type(section.size) == 'number' and section.size > 0 and section.size < 1 then
		pane.size = section.size
	end
	return pane
end

--- The bridge is in use: not opted out (`KOALA_EDITOR_NO_BRIDGE`) and a `bridge.json` is there.
--- The same test `bin/sidekick-editor-proxy-gedit` makes.
---@return boolean
function M.wanted()
	local off = vim.env.KOALA_EDITOR_NO_BRIDGE
	return (off == nil or off == '' or off == '0') and M.editor_cmd() ~= nil
end

--- Run `agents-bridge serve --detach` (4.4), at most once per Neovim session, when the binary is
--- on `PATH`. It is single-instance and returns once the server is up.
---@param why string what made a bridge needed, for the log
---@param cb fun()
local function start_bridge(why, cb)
	local exe = vim.fn.exepath('agents-bridge')
	if not state.autostart or state.started_bridge or exe == '' then
		log_once(
			'nostart',
			'not starting a bridge (%s): %s',
			why,
			not state.autostart and 'autostart off' or state.started_bridge and 'already ran serve --detach this session' or 'agents-bridge is not on PATH'
		)
		return cb()
	end
	state.started_bridge = true
	local env = state.dir and vim.tbl_extend('force', vim.fn.environ(), { AGENTS_BRIDGE_DIR = state.dir }) or nil
	local t0 = vim.uv.hrtime()
	log('starting bridge: %s serve --detach (once per Neovim session); why: %s', exe, why)
	local ok = pcall(vim.system, { exe, 'serve', '--detach' }, { env = env, text = true }, function(res)
		vim.schedule(function()
			log(
				'serve --detach returned code=%s in %d ms%s',
				tostring(res.code),
				ms_since(t0),
				res.code ~= 0 and (' stderr=' .. tostring(res.stderr):sub(1, 200)) or ''
			)
			cb()
		end)
	end)
	if not ok then
		log('serve --detach could not be run')
		cb()
	end
end

---@return boolean
function M.connected()
	return state.connected
end

--- Register a handler for an event (`editor.open`, `editor.released`, `draft.changed`,
--- `delivered`, `expired`), called as `fn(agent, data)` on the main loop.
---@param ev string
---@param fn fun(agent: string, data: table)
function M.on(ev, fn)
	state.handlers[ev] = state.handlers[ev] or {}
	table.insert(state.handlers[ev], fn)
end

--- Called with `true` after each (re)connect is ready and `false` when it drops.
---@param fn fun(connected: boolean)
function M.on_state(fn)
	table.insert(state.on_state, fn)
end

---@param connected boolean
local function set_connected(connected)
	if state.connected == connected then
		return
	end
	state.connected = connected
	state.driver_sent = false
	for _, fn in ipairs(state.on_state) do
		pcall(fn, connected)
	end
end

local function write(msg)
	local pipe = state.tcp
	if not pipe or pipe:is_closing() then
		return false
	end
	pipe:write(vim.json.encode(msg) .. '\n')
	return true
end

local function fail_waiting(code, message)
	local waiting = state.waiting
	state.waiting = {}
	for _, w in pairs(waiting) do
		if not w.timer:is_closing() then
			w.timer:stop()
			w.timer:close()
		end
		vim.schedule(function()
			w.cb({ ok = false, error = { code = code, message = message } })
		end)
	end
end

--- Send a request; `cb` gets the whole reply, `{ok=true,result=...}` or `{ok=false,error={code,message,data}}`.
---@param op string
---@param args? table
---@param cb? fun(res: table)
function M.request(op, args, cb)
	local user_cb = cb or function() end
	local t0 = vim.uv.hrtime()
	cb = function(res)
		local quiet = op == 'draft.put' or op == 'draft.get' -- on every focus change and CursorHold
		if not res.ok then
			log('request %s failed after %d ms: %s', op, ms_since(t0), res.error and res.error.code or '?')
		elseif not quiet and op ~= 'hello' then
			log('request %s ok in %d ms', op, ms_since(t0))
		end
		user_cb(res)
	end
	if not state.tcp or (not state.connected and op ~= 'hello') then
		return vim.schedule(function()
			cb({ ok = false, error = { code = 'unavailable', message = 'agents-bridge is not connected' } })
		end)
	end
	state.next_id = state.next_id + 1
	local id = state.next_id
	local timer = assert(vim.uv.new_timer())
	timer:start(
		op:find('^agent%.') and (state.agent_timeout_ms or AGENT_REQUEST_TIMEOUT_MS) or (state.timeout_ms or REQUEST_TIMEOUT_MS),
		0,
		vim.schedule_wrap(function()
			local w = state.waiting[id]
			if w then
				state.waiting[id] = nil
				if not timer:is_closing() then
					timer:close()
				end
				cb({ ok = false, error = { code = 'unavailable', message = op .. ' timed out' } })
			end
		end)
	)
	state.waiting[id] = { cb = cb, timer = timer }
	write({ t = 'req', id = id, op = op, args = args or vim.empty_dict() })
end

--- `request` that blocks (pumping the event loop) for up to `ms`. For code that needs the
--- answer now, such as tests and quit-time cleanup.
---@param op string
---@param args? table
---@param ms? integer
---@return table res
function M.request_sync(op, args, ms)
	local reply
	M.request(op, args, function(res)
		reply = res
	end)
	vim.wait(ms or 3000, function()
		return reply ~= nil
	end, 5)
	return reply or { ok = false, error = { code = 'unavailable', message = op .. ' timed out' } }
end

---@param msg table a request from the bridge
local function on_daemon_request(msg)
	local function reply(ok, result)
		write({ t = 'res', id = msg.id, ok = ok, result = ok and (result or vim.empty_dict()) or nil, error = not ok and result or nil })
	end
	if msg.op == 'driver.press' and state.driver then
		local args = msg.args or {}
		local t0 = vim.uv.hrtime()
		local ok, pressed, how = pcall(state.driver, args.agent, args.key)
		log(
			'driver.press received agent=%s key=%s: %s via %s in %d ms',
			tostring(args.agent),
			tostring(args.key),
			ok and pressed and 'pressed' or 'not pressed',
			ok and how or ('error: ' .. tostring(pressed)),
			ms_since(t0)
		)
		if ok and pressed then
			return reply(true, {})
		end
		return reply(false, { code = 'unavailable', message = 'no terminal for ' .. tostring(args.agent) })
	end
	log('unsupported request from the bridge: %s', tostring(msg.op))
	reply(false, { code = 'unsupported', message = 'unsupported request ' .. tostring(msg.op) })
end

---@param msg table
local function on_message(msg)
	if msg.t == 'res' then
		local w = state.waiting[msg.id]
		if w then
			state.waiting[msg.id] = nil
			if not w.timer:is_closing() then
				w.timer:stop()
				w.timer:close()
			end
			w.cb(msg)
		end
	elseif msg.t == 'evt' then
		if msg.ev ~= 'draft.changed' then
			log('event %s agent=%s', tostring(msg.ev), tostring(msg.agent))
		end
		for _, fn in ipairs(state.handlers[msg.ev] or {}) do
			pcall(fn, msg.agent, type(msg.data) == 'table' and msg.data or {})
		end
	elseif msg.t == 'req' then
		on_daemon_request(msg)
	end
end

---@type fun(max?: integer)
local reconnect

---@param pipe uv.uv_tcp_t
---@param no_reconnect? boolean the caller schedules the next attempt
---@param why? string
local function drop(pipe, no_reconnect, why)
	if state.tcp == pipe then
		if state.connected then
			log('disconnected: %s (up for %d s)', why or 'closed', state.up_at and ms_since(state.up_at) / 1000 or 0)
		end
		state.tcp = nil
		state.connecting = false
		fail_waiting('unavailable', 'agents-bridge connection closed')
		set_connected(false)
	end
	if not pipe:is_closing() then
		pipe:read_stop()
		pipe:close()
	end
	if state.enabled and not no_reconnect then
		reconnect()
	end
end

--- Register as the driver, once per connection: the on-connect `on_state` refresh and `restore()`
--- both want to, and the first one wins.
---@param agents string[]
---@param force boolean? send again even when already sent (the set changed)
local function register_driver(agents, force)
	if state.driver_sent and not force then
		return
	end
	state.driver_sent = true
	log('driver.register %s', table.concat(agents, ','))
	M.request('driver.register', { agents = agents })
end

--- Everything a fresh connection needs to be as before: subscriptions, driver, claims.
local function restore()
	for agent in pairs(state.subscribed) do
		M.request('subscribe', { agent = agent })
	end
	if state.driver then
		register_driver(state.driver_agents or {})
	end
	for agent in pairs(state.claims) do
		M.request('editor.claim', { agent = agent })
	end
end

local function connect()
	if not state.enabled or state.tcp or state.connecting then
		return
	end
	-- bridge.json is read afresh on every attempt: a restarted bridge has a new port and token
	local info = M.info()
	if not info then
		log_once('nofile', 'no bridge.json in %s', M.state_dir())
		if state.autostart and not state.started_bridge and vim.fn.exepath('agents-bridge') ~= '' then
			state.connecting = true
			return start_bridge('no bridge.json', function()
				state.connecting = false
				state.backoff = MIN_BACKOFF
				connect()
			end)
		end
		-- no bridge: look again now and then, it may be started by another client
		return reconnect()
	end
	local tcp = vim.uv.new_tcp()
	if not tcp then
		return reconnect()
	end
	if state.last_port ~= info.port then
		log('bridge.json port=%d pid=%s%s', info.port, tostring(info.pid), state.last_port and (' (was ' .. state.last_port .. ')') or '')
		state.last_port = info.port
	end
	state.tcp = tcp
	state.connecting = true
	tcp:connect('127.0.0.1', info.port, function(err)
		if err then
			return vim.schedule(function()
				log_once('refused' .. info.port, 'connect to 127.0.0.1:%d failed: %s', info.port, tostring(err))
				-- a stale bridge.json (the bridge died without cleaning up): start one, once
				local starting = state.autostart and not state.started_bridge and vim.fn.exepath('agents-bridge') ~= ''
				drop(tcp, starting)
				if starting then
					start_bridge('stale bridge.json: connect to port ' .. info.port .. ' failed', function()
						state.backoff = MIN_BACKOFF
						connect()
					end)
				end
			end)
		end
		local buf = ''
		tcp:read_start(function(read_err, data)
			if read_err or not data then
				return vim.schedule(function()
					drop(tcp, false, read_err and tostring(read_err) or 'closed by the bridge')
				end)
			end
			buf = buf .. data
			while true do
				local nl = buf:find('\n', 1, true)
				if not nl then
					break
				end
				local line = buf:sub(1, nl - 1)
				buf = buf:sub(nl + 1)
				local ok, msg = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
				if ok and type(msg) == 'table' then
					vim.schedule(function()
						on_message(msg)
					end)
				end
			end
		end)
		vim.schedule(function()
			state.connecting = false
			local name = state.name or ('koalavim pid=' .. vim.fn.getpid())
			log('connected to 127.0.0.1:%d, hello as "%s"', info.port, name)
			M.request('hello', {
				version = PROTOCOL,
				role = 'editor',
				name = name,
				token = info.token,
			}, function(res)
				if not res.ok then
					-- `unauthorized` (a stale token) closes the connection and the retry re-reads bridge.json;
					-- a `version` mismatch is final until the bridge or this client is upgraded
					if res.error and res.error.code == 'version' then
						state.enabled = false
						vim.notify_once('agents-bridge speaks another protocol version; the prompt bridge is off', vim.log.levels.WARN)
					end
					return
				end
				state.backoff = MIN_BACKOFF
				state.fails, state.up_at = 0, vim.uv.hrtime()
				blog.reset_once()
				log('hello ok session=%s; connection up', tostring(res.result and res.result.session))
				set_connected(true)
				restore()
			end)
		end)
	end)
end

---@param max? integer longest wait before the next try, default MAX_BACKOFF
reconnect = function(max)
	if not state.enabled then
		return
	end
	if state.timer and not state.timer:is_closing() then
		state.timer:stop()
		state.timer:close()
	end
	local delay = state.backoff
	state.fails = state.fails + 1
	-- the first few waits only: a bridge that stays away must not fill the log
	if state.fails <= 6 then
		log('reconnect in %d ms (attempt %d)', delay, state.fails)
	end
	state.backoff = math.min(state.backoff * 2, max or MAX_BACKOFF)
	local timer = assert(vim.uv.new_timer())
	state.timer = timer
	timer:start(
		delay,
		0,
		vim.schedule_wrap(function()
			if not timer:is_closing() then
				timer:close()
			end
			if state.timer == timer then
				state.timer = nil
			end
			connect()
		end)
	)
end

--- Connect, and keep reconnecting with a backoff (200 ms doubling up to 5 s) until `stop`.
---@param opts? { state_dir?: string, name?: string, autostart?: boolean }
function M.start(opts)
	opts = opts or {}
	state.dir = opts.state_dir or state.dir
	if opts.autostart ~= nil then
		state.autostart = opts.autostart
	end
	state.name = opts.name or state.name
	state.timeout_ms = opts.timeout_ms or state.timeout_ms -- tests: shorter than REQUEST_TIMEOUT_MS
	state.agent_timeout_ms = opts.agent_timeout_ms or state.agent_timeout_ms
	log('starting the client (state dir %s, autostart %s)', M.state_dir(), tostring(state.autostart))
	state.enabled = true
	state.backoff = MIN_BACKOFF
	connect()
end

function M.stop()
	log('client stopped')
	state.enabled = false
	if state.timer and not state.timer:is_closing() then
		state.timer:stop()
		state.timer:close()
	end
	state.timer = nil
	local pipe = state.tcp
	if pipe and not pipe:is_closing() then
		state.tcp = nil
		fail_waiting('unavailable', 'agents-bridge was stopped')
		pipe:read_stop()
		pipe:close()
	end
	state.connecting = false
	set_connected(false)
end

--- Subscribe to the events of agents this Neovim hosts; agents left out of `agents` are
--- unsubscribed. Remembered across reconnects.
---@param agents string[]
function M.set_subscriptions(agents)
	local want = {}
	for _, agent in ipairs(agents) do
		want[agent] = true
	end
	for agent in pairs(state.subscribed) do
		if not want[agent] then
			state.subscribed[agent] = nil
			if state.connected then
				M.request('unsubscribe', { agent = agent })
			end
		end
	end
	for agent in pairs(want) do
		if not state.subscribed[agent] then
			state.subscribed[agent] = true
			if state.connected then
				M.request('subscribe', { agent = agent })
			end
		end
	end
end

--- Answer `driver.press` for these agents: `press(agent, key)` presses `'editor'` (open the
--- external editor, Ctrl-G) or `'enter'` in the agent's terminal and returns whether it did.
---@param agents string[]
---@param press fun(agent: string, key: string): boolean
function M.set_driver(agents, press)
	state.driver_agents = agents
	state.driver = press
	if state.connected then
		register_driver(agents, true)
	end
end

---@param agent string
---@param cb? fun(res: table)
function M.claim(agent, cb)
	state.claims[agent] = true
	M.request('editor.claim', { agent = agent }, cb)
end

---@param agent string
---@param cb? fun(res: table)
function M.release(agent, cb)
	state.claims[agent] = nil
	M.request('editor.release', { agent = agent }, cb)
end

--- Put `text` in the agent's prompt box (the daemon presses Ctrl-G for the round trip).
---@param agent string
---@param text? string defaults to the draft
---@param cb? fun(res: table)
function M.fill(agent, text, cb)
	M.request('agent.fill', { agent = agent, text = text }, cb)
end

---@param agent string
---@param cb fun(res: table) result: `{text, rev}`
function M.draft_get(agent, cb)
	M.request('draft.get', { agent = agent }, cb)
end

--- Write the draft, based on the revision last seen. A stale base answers
--- `error.code == 'conflict'` with `error.data = {text, rev}`.
---@param agent string
---@param text string
---@param base integer
---@param force? boolean
---@param cb? fun(res: table)
function M.draft_put(agent, text, base, force, cb)
	M.request('draft.put', { agent = agent, text = text, base = base, force = force or nil }, cb)
end

--- Whether a reply names a revision conflict.
---@param res table
---@return boolean
function M.is_conflict(res)
	return not res.ok and res.error and res.error.code == 'conflict'
end

return M
