local M = {}

local PATTERN = { '.kvim.conf', 'default_kvim.conf' }
local json_file = require('KoalaVim.utils.json_file')

function M.get_repo_conf()
	local toplevel = vim.fn.system("git rev-parse --show-toplevel | tr -d '\\n'")
	if toplevel:find('fatal: ') then
		return nil
	end

	local conf = toplevel .. '/.kvim.conf'
	if vim.fn.filereadable(conf) == 1 then
		return conf
	end

	-- Fallback: check the main worktree root (common dir's parent)
	local common = vim.fn.system("git rev-parse --git-common-dir | tr -d '\\n'")
	if not common:find('fatal: ') then
		local main_root = vim.fn.fnamemodify(common, ':h')
		local main_conf = main_root .. '/.kvim.conf'
		if vim.fn.filereadable(main_conf) == 1 then
			return main_conf
		end
	end

	return conf
end

function M.get_user_conf()
	if vim.env.KOALA_KVIM_CONF then -- prioritize `kv` conf
		return vim.env.KOALA_KVIM_CONF
	end
	return vim.fn.expand('$HOME') .. '/.kvim.conf'
end

-- Set by `kv` (always, even if the file doesn't exist). nil without `kv`.
function M.get_env_conf()
	local env_conf = vim.env.KOALA_ENV_KVIM_CONF
	if env_conf == nil or env_conf == '' then
		return nil
	end
	return env_conf
end

local function _get_kvim_dir()
	local info = debug.getinfo(1, 'S')
	local curr_path = string.match(info.source, '^@(.*)')

	return curr_path:gsub('lua/KoalaVim/conf.lua', '')
end

function M.get_kvim_conf()
	return _get_kvim_dir() .. '/default_kvim.conf'
end

function M.reg_autocmd()
	vim.api.nvim_create_autocmd('BufEnter', {
		pattern = PATTERN,
		callback = function(events)
			vim.api.nvim_buf_set_option(events.buf, 'filetype', 'json')
		end,
	})
end

function M.get_scheme()
	return {
		description = 'KoalaVim config',
		fileMatch = PATTERN,
		name = 'KoalaVim',
		url = _get_kvim_dir() .. '/config_scheme.jsonc',
	}
end

local function _verify(opts_tbl, scope_string)
	local valid = true
	for key, value in pairs(opts_tbl) do
		if type(value) == 'table' then
			_verify(value, scope_string and scope_string .. key .. '.' or nil)
		else
			if value == vim.NIL then
				if scope_string then
					-- TODO: better warnings
					-- stylua: ignore
					print(scope_string .. key .. " isn't configured (you can turn off this message by passing `warnings = false` in koala opts)")
					valid = false
				else
					-- If warnings aren't on just return return false
				end
			end
		end
	end

	return valid
end

function M.verify(opts_tbl)
	return _verify(opts_tbl, nil)
end

--- The merged config, without making it `require('KoalaVim').conf`.
---@param opts? { repo?: boolean } `repo = false` leaves out the repo's `.kvim.conf` (finding it runs git)
---@return table
function M.load_layers(opts)
	local default = json_file.load(M.get_kvim_conf(), false)
	local user = json_file.load(M.get_user_conf(), true)
	local env = json_file.load(M.get_env_conf(), false) -- optional, never auto-created
	local repo = (opts and opts.repo == false) and {} or json_file.load(M.get_repo_conf(), false)
	-- Normalize each layer before merging so legacy settings preserve layer
	-- precedence, and an explicit mux.split wins within the same layer.
	for _, layer in ipairs({ default, user, env, repo }) do
		if layer.ai and layer.ai.mux_split ~= nil then
			layer.ai.mux = layer.ai.mux or {}
			if layer.ai.mux.split == nil then
				layer.ai.mux.split = layer.ai.mux_split
			end
			layer.ai.mux_split = nil
		end
	end
	-- Precedence (lowest -> highest): defaults < user < env < repo
	-- 'keep' means the leftmost argument wins, so the order below is reversed.
	return vim.tbl_deep_extend('keep', repo, env, user, default)
end

function M.load()
	local conf = M.load_layers()

	-- TODO: show config verification warnings in the dashboard
	-- _verify(conf, '')
	require('KoalaVim').conf = conf
end

return M
