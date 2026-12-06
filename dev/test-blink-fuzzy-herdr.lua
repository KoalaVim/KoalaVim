-- Run from KoalaVim: nvim --headless -u NONE -l dev/test-blink-fuzzy-herdr.lua
-- Checks where KoalaVim's blink.cmp config enables the fuzzy_herdr compat source.
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
vim.opt.rtp:append(root .. '/../blink.cmp')
package.preload.snippy = function()
	return {}
end
package.preload['ofirkai.plugins.nvim-cmp'] = function()
	return { kind_icons = {}, design = { border = 'single' } }
end
package.preload.KoalaVim = function()
	return { conf = { autocomplete = { ghost_text = true, menu_height = 5, kind_icons = { Function = 'F' } } } }
end

local specs = dofile(root .. '/lua/KoalaVim/plugins/autocomplete.lua')
local main, herdr
for _, spec in ipairs(specs) do
	if spec[1] == 'saghen/blink.cmp' then
		main = spec
	elseif spec[1] == 'KoalaVim/cmp-fuzzy-herdr' then
		herdr = spec
	end
end
assert(vim.tbl_contains(main.dependencies, 'KoalaVim/cmp-fuzzy-herdr'))
assert(vim.tbl_contains(herdr.dependencies, 'KoalaVim/fuzzy.nvim'))

local opts = main.opts(nil, { lsp_max_item_count = 7 })
assert(opts.lsp_max_item_count == nil, 'KoalaVim-only opts must not reach blink')
assert(opts.sources.providers.lsp.max_items == 7)

local provider = opts.sources.providers.fuzzy_herdr
assert(provider.module == 'blink.compat.source' and provider.max_items == 10)
assert(provider.score_offset < opts.sources.providers.buffer.score_offset, 'herdr ranks below buffer words')

local function index(list, name)
	for i, v in ipairs(list) do
		if v == name then
			return i
		end
	end
end
local default = opts.sources.default
assert(index(default, 'fuzzy_herdr') > index(default, 'buffer'))
assert(index(opts.sources.per_filetype.toml, 'fuzzy_herdr'))
assert(index(opts.sources.per_filetype.dapui_watches, 'fuzzy_herdr'))

local getcmdtype = vim.fn.getcmdtype
local function cmdline_sources(type, line)
	vim.fn.getcmdtype = function()
		return type
	end
	vim.fn.getcmdline = function()
		return line
	end
	return opts.cmdline.sources()
end
assert(index(cmdline_sources('/', 'foo'), 'fuzzy_herdr'))
assert(not index(cmdline_sources(':', 'e foo'), 'fuzzy_herdr'))
assert(#cmdline_sources(':', 'Man printf') == 0, ':Man arguments are not completed')
vim.fn.getcmdtype = getcmdtype

-- Every LSP kind has an icon: blink's defaults, overridden by autocomplete.kind_icons
local icons =
	vim.tbl_deep_extend('force', require('blink.cmp.config').appearance.kind_icons, opts.appearance.kind_icons)
for name, value in pairs(require('blink.cmp.types').CompletionItemKind) do
	if type(name) == 'string' then
		assert(icons[name] and icons[name] ~= '', 'no icon for kind ' .. name)
	end
end
assert(icons.Function == 'F', 'autocomplete.kind_icons overrides a default')
assert(opts.completion.menu.max_height == 5 + 2, 'autocomplete.menu_height items, plus the border')

print('KoalaVim blink integration: dependencies, four source contexts and ranking passed')
vim.cmd('qa!')
