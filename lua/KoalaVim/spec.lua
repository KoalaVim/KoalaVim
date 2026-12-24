local M = {}

-- `KOALA_MODE=edit-prompt` (`kv --edit-prompt`): the light start for editing an agent's prompt.
-- Only the plugins in `ai.edit_prompt.eager` (the theme, which-key, completion, autopairs,
-- markdown editing, the statusline, noice, dressing and snacks) keep their own load settings.
-- snacks must be eager: its notifier sets `vim.notify`, and loaded later it overrides noice's.
-- Every other KoalaVim plugin becomes `lazy` and loses its `event`, so it stays installed and loads through its `keys`, `cmd` or `ft`, or when
-- something requires it. The person's own specs (the env's `plugins/`) are not touched.

-- Used when `ai.edit_prompt.eager` is not set
local DEFAULT_EAGER = {
	'KoalaVim',
	'lazy.nvim',
	'ofirkai.nvim',
	'which-key.nvim',
	'blink.cmp',
	'nvim-autopairs',
	'render-markdown.nvim',
	'nvim-treesitter',
	'lualine.nvim',
	'noice.nvim',
	'dressing.nvim',
	'snacks.nvim',
}

---@return boolean
function M.light()
	return vim.env.KOALA_MODE == 'edit-prompt'
end

--- `ai.edit_prompt.eager` as a set of plugin names. The config is read from the default, user and
--- env layers (the repo's `.kvim.conf` needs git, and the real load is still to come).
---@return table<string, true>
local function eager_set()
	local names = DEFAULT_EAGER
	local ok, conf = pcall(function()
		return require('KoalaVim.conf').load_layers({ repo = false })
	end)
	local eager = ok and type(conf) == 'table' and conf.ai and conf.ai.edit_prompt and conf.ai.edit_prompt.eager
	if type(eager) == 'table' then
		names = eager
	end
	-- KoalaVim itself and lazy.nvim cannot be made lazy
	local set = { KoalaVim = true, ['lazy.nvim'] = true }
	for _, name in ipairs(names) do
		set[name] = true
	end
	return set
end

--- The name lazy.nvim gives a plugin spec.
---@param spec table|string
---@return string?
local function plugin_name(spec)
	if type(spec) == 'table' and spec.name then
		return spec.name
	end
	local src = type(spec) == 'string' and spec or spec[1] or spec.url or spec.dir
	return type(src) == 'string' and (src:gsub('%.git$', ''):match('([^/]+)$')) or nil
end

---@param spec any a lazy.nvim spec (a plugin, a list of them, or an import)
---@param eager table<string, true>
---@return any
local function lighten(spec, eager)
	if type(spec) == 'string' then
		return eager[plugin_name(spec)] and spec or { spec, lazy = true }
	end
	if type(spec) ~= 'table' then
		return spec
	end
	if spec.import then
		return spec
	end
	if #spec > 1 or (spec[1] == nil and not (spec.dir or spec.url)) or type(spec[1]) == 'table' then
		-- a list of specs
		local list = {}
		for k, v in pairs(spec) do
			list[k] = lighten(v, eager)
		end
		return list
	end
	if eager[plugin_name(spec)] then
		return spec
	end
	local light = vim.tbl_extend('force', spec, { lazy = true })
	light.event = nil
	if spec.dependencies then
		light.dependencies = lighten(spec.dependencies, eager)
	end
	return light
end

--- `{ import = module }` that loads the module's specs through `lighten`.
---@param module string
---@param eager table<string, true>
---@return table
local function light_import(module, eager)
	return {
		name = module .. ' (edit-prompt)',
		import = function()
			local specs = {}
			require('lazy.core.util').lsmod(module, function(modname, modpath)
				local chunk = assert(loadfile(modpath))
				package.loaded[modname] = nil
				specs[#specs + 1] = lighten(chunk(), eager)
			end)
			return specs
		end,
	}
end

---@param spec table
---@return table
function M.build(spec)
	if not M.light() then
		return spec
	end
	local eager = eager_set()
	local out = {}
	for _, item in ipairs(spec) do
		if type(item.import) ~= 'string' then
			out[#out + 1] = item
		else
			-- `{ 'owner/plugin', import = ... }` is the plugin and the import
			if item[1] then
				out[#out + 1] = { item[1] }
			end
			out[#out + 1] = light_import(item.import, eager)
		end
	end
	return out
end

return M.build({
	{ 'KoalaVim/KoalaVim', import = 'KoalaVim.plugins' },

	{ import = 'KoalaVim.plugins.hydra/hydras/helpers' },
	{ import = 'KoalaVim.plugins.hydra/hydras' },
	{ import = 'KoalaVim.plugins.hydra' },
	{ import = 'KoalaVim.plugins.lsp.servers' },
	{ import = 'KoalaVim.plugins.lsp' },
})
