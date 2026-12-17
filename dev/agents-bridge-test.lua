-- Shared by the bridge tests: the real `agents-bridge serve` (on PATH) in a temporary state dir,
-- and `agents-bridge editor` calls. Never touches the person's own bridge: `$AGENTS_BRIDGE_DIR`
-- is set to the temporary dir for this Neovim and everything it starts.
local M = {}

function M.exe()
	local exe = vim.fn.exepath('agents-bridge')
	assert(exe ~= '', 'agents-bridge is not on PATH (`make install` in its repo)')
	return exe
end

---@return { dir: string, start: fun(), stop: fun(), editor: fun(file: string, env?: table): vim.SystemCompleted, info: fun(): table }
function M.new()
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, 'p')
	vim.env.AGENTS_BRIDGE_DIR = dir
	-- KoalaVim's own bridge log goes to the temporary dir too
	local log_path = dir .. '-koalavim-agents-bridge.log'
	vim.env.KOALA_BRIDGE_LOG = log_path
	local d = { dir = dir, log_path = log_path }
	local info_path = dir .. '/bridge.json'
	local function run(args, env)
		return vim.system(vim.list_extend({ M.exe() }, args), {
			text = true,
			env = vim.tbl_extend('force', { AGENTS_BRIDGE_DIR = dir }, env or {}),
		}):wait(15000)
	end
	function d.start()
		local r = run({ 'serve', '--detach' })
		assert(r.code == 0, vim.inspect(r))
		assert(vim.wait(10000, function()
			return vim.uv.fs_stat(info_path) ~= nil
		end, 20), 'the bridge did not start')
	end
	function d.stop()
		if vim.uv.fs_stat(info_path) then
			run({ 'stop' })
			assert(vim.wait(10000, function()
				return vim.uv.fs_stat(info_path) == nil
			end, 20), 'the bridge did not stop')
		end
	end
	function d.info()
		return vim.json.decode(table.concat(vim.fn.readfile(info_path), '\n'))
	end
	--- Run `agents-bridge editor <file>` as an agent in a pane would (blocks until it exits). A
	--- call nobody takes runs the fallback editor, a no-op here.
	function d.editor(file, env)
		return run({ 'editor', file }, vim.tbl_extend('force', { AGENTS_BRIDGE_FALLBACK_EDITOR = 'true' }, env or {}))
	end
	return d
end

return M
