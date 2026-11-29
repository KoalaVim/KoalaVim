-- Herdr desktop app (herdr-app) backend for Navigator.nvim.
--
-- herdr-app runs its terminals in herdr-core, which sets HC_TERMINAL_ID (the
-- TUI's HERDR_PANE_ID is not set). Navigator runs `wincmd <dir>` first and only
-- calls us at the edge of Neovim's layout, where we ask the app to move focus
-- from its focused pane (this one) over `$HERDR_APP_HOME/herdr-app.sock`.
--
-- No pane marker: the app knows which program runs in each terminal.

---@private
---@class KoalaHerdrApp: Vi
---@field private socket_path string
---@field private payloads table<Direction, string>
local HerdrApp = require('Navigator.mux.vi'):new()

local uv = vim.uv or vim.loop

local DIR_MAP = { h = 'left', j = 'down', k = 'up', l = 'right' }

---@return string
local function app_home()
	local home = vim.env.HERDR_APP_HOME
	if home and home ~= '' then
		return home
	end
	local config = vim.env.XDG_CONFIG_HOME
	if not config or config == '' then
		config = vim.env.HOME .. '/.config'
	end
	return config .. '/herdr-app'
end

---Creates a new herdr-app navigator instance.
---@return KoalaHerdrApp
function HerdrApp:new()
	local terminal = vim.env.HC_TERMINAL_ID
	assert(terminal and terminal ~= '', '[Navigator] Not running inside herdr-app!')

	local payloads = {}
	for wincmd_dir, dir in pairs(DIR_MAP) do
		payloads[wincmd_dir] = vim.json.encode({ ['do'] = 'pane.go', args = { direction = dir } }) .. '\n'
	end

	---@type KoalaHerdrApp
	local state = {
		socket_path = app_home() .. '/herdr-app.sock',
		payloads = payloads,
	}
	self.__index = self
	return setmetatable(state, self)
end

---Switch pane in herdr-app via its control socket.
---@param direction Direction See |navigator.api.Direction|
---@return KoalaHerdrApp
function HerdrApp:navigate(direction)
	local payload = self.payloads[direction]
	if not payload then
		return self
	end

	local pipe = uv.new_pipe(false)
	if not pipe then
		self:_navigate_cli(direction)
		return self
	end

	pipe:connect(self.socket_path, function(err)
		if err then
			pipe:close()
			vim.schedule(function()
				self:_navigate_cli(direction)
			end)
		else
			-- The app answers one JSON line; wait for it so the request is not
			-- dropped by closing the connection first.
			pipe:write(payload)
			pipe:read_start(function()
				pipe:close()
			end)
		end
	end)

	return self
end

---CLI fallback when the socket isn't reachable.
---@param direction Direction
function HerdrApp:_navigate_cli(direction)
	local dir = DIR_MAP[direction]
	if not dir then
		return
	end
	vim.system({ 'herdr-app', 'do', 'pane.go', '--direction', dir }, { text = true }, function(out)
		if out.code ~= 0 then
			local msg = vim.trim(((out.stderr or '') .. (out.stdout or '')):gsub('%s+', ' '))
			vim.schedule(function()
				vim.notify('herdr-app pane.go failed: ' .. msg, vim.log.levels.WARN)
			end)
		end
	end)
end

return HerdrApp
