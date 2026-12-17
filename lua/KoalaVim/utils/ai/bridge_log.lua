-- A small append-only log of KoalaVim's agents-bridge steps, so a bridge stop/restart and a Ctrl-G
-- round trip can be lined up by timestamp with the bridge's own `bridge.log` and the other
-- clients' logs. KoalaVim has no logging helper of its own, so this writes
-- `stdpath('log')/koalavim-agents-bridge.log` (`$KOALA_BRIDGE_LOG` names another file; the dev
-- tests use that). One line per event: `2026-12-15T19:33:04.123Z [koalavim pid=123] text`.
-- Capped at 1 MiB (the old file becomes `<file>.1`). Never put the token or prompt text in a line.
local M = {}

local MAX_BYTES = 1024 * 1024

---@return string
function M.path()
	local env = vim.env.KOALA_BRIDGE_LOG
	if env and env ~= '' then
		return env
	end
	return vim.fs.joinpath(vim.fn.stdpath('log'), 'koalavim-agents-bridge.log')
end

---@return string
local function stamp()
	local sec, usec = vim.uv.gettimeofday()
	return os.date('!%Y-%m-%dT%H:%M:%S', sec) .. ('.%03dZ'):format(math.floor(usec / 1000))
end

local pid = vim.fn.getpid()

--- Append one line. `fmt` and `...` go through `string.format`, so a `%` in an argument is safe.
---@param fmt string
---@param ... any
function M.log(fmt, ...)
	local args = { n = select('#', ...), ... }
	pcall(function()
		local text = args.n > 0 and fmt:format(unpack(args, 1, args.n)) or fmt
		local file = M.path()
		local line = ('%s [koalavim pid=%d] %s\n'):format(stamp(), pid, (text:gsub('[\r\n]+', ' ')))
		vim.fn.mkdir(vim.fs.dirname(file), 'p')
		local stat = vim.uv.fs_stat(file)
		if stat and stat.size + #line > MAX_BYTES then
			os.rename(file, file .. '.1')
		end
		local f = assert(io.open(file, 'a'))
		f:write(line)
		f:close()
	end)
end

local once = {} ---@type table<string, true>

--- `log` once per `key` until `reset_once()`: for conditions that repeat on every retry.
---@param key string
---@param fmt string
---@param ... any
function M.log_once(key, fmt, ...)
	if once[key] then
		return
	end
	once[key] = true
	M.log(fmt, ...)
end

function M.reset_once()
	once = {}
end

return M
