-- Types code at a human pace and measures keystroke -> completion menu latency.
-- Works with blink.cmp and nvim-cmp, so two kv envs can be compared:
--   kv --env <env> --headless -c 'luafile dev/bench-completion.lua' lua/KoalaVim/utils/misc.lua
-- Env vars: BENCH_KEY_MS (gap between keys, default 120), BENCH_OUT (write JSON results),
-- BENCH_DROP (blink only: comma-separated sources to leave out, to see what one costs)
local KEY_MS = tonumber(vim.env.BENCH_KEY_MS) or 120
local LINES = {
	'local bufs = vim.api.nvim_list_bufs()',
	'for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do',
	'vim.notify(string.format(table.concat(lines), vim.log.levels.WARN))',
	'local ok, result = pcall(require, M.config)',
	'vim.keymap.set(mode, lhs, function() return vim.fn.expand() end)',
}

local hrtime = vim.uv.hrtime
local engine
local key_t, first_ms, last_ms
local samples = { first = {}, last = {} }
local misses = 0

local function on_menu_update()
	if key_t then
		local ms = (hrtime() - key_t) / 1e6
		first_ms = first_ms or ms
		last_ms = ms
	end
end

local function hook_engine()
	if package.loaded['blink.cmp'] or pcall(require, 'blink.cmp.completion.list') then
		engine = 'blink.cmp'
		require('lazy').load({ plugins = { 'blink.cmp' } })
		require('KoalaVim.utils.completion_profiler').start()
		local drop = vim.split(vim.env.BENCH_DROP or '', ',', { trimempty = true })
		local sources = require('blink.cmp.config').sources
		sources.default = vim.tbl_filter(function(id)
			return not vim.tbl_contains(drop, id)
		end, sources.default)
		local list = require('blink.cmp.completion.list')
		list.show_emitter:on(on_menu_update)
		list.hide_emitter:on(on_menu_update)
	else
		engine = 'nvim-cmp'
		require('lazy').load({ plugins = { 'nvim-cmp' } })
		local view = require('cmp.view')
		local open, close = view.open, view.close
		view.open = function(...)
			local r = open(...)
			on_menu_update()
			return r
		end
		view.close = function(...)
			local r = close(...)
			on_menu_update()
			return r
		end
	end
end

local function settle_key()
	if key_t then
		if first_ms then
			table.insert(samples.first, first_ms)
			table.insert(samples.last, last_ms)
		else
			misses = misses + 1
		end
	end
	key_t, first_ms, last_ms = nil, nil, nil
end

local function stats(list)
	local s = vim.deepcopy(list)
	table.sort(s)
	local sum = 0
	for _, v in ipairs(s) do
		sum = sum + v
	end
	local function p(q)
		return s[math.max(1, math.ceil(#s * q))] or 0
	end
	return { n = #s, avg = #s > 0 and sum / #s or 0, p50 = p(0.5), p95 = p(0.95), max = s[#s] or 0 }
end

local function finish()
	settle_key()
	local out = { engine = engine, key_ms = KEY_MS, misses = misses }
	out.first = stats(samples.first)
	out.last = stats(samples.last)
	print(string.format('engine=%s keys=%d no-update=%d', engine, out.first.n + misses, misses))
	for _, k in ipairs({ 'first', 'last' }) do
		local s = out[k]
		print(string.format('%-5s n=%d avg=%.1f p50=%.1f p95=%.1f max=%.1f', k, s.n, s.avg, s.p50, s.p95, s.max))
	end
	if engine == 'blink.cmp' then
		print(table.concat(require('KoalaVim.utils.completion_profiler').report_lines(), '\n'))
	end
	if vim.env.BENCH_OUT then
		vim.fn.writefile({ vim.json.encode(out) }, vim.env.BENCH_OUT)
	end
	vim.cmd('qa!')
end

-- Every key of every line, one per KEY_MS, each line on a new line below
local keys = {}
for _, line in ipairs(LINES) do
	table.insert(keys, { raw = '<Esc>Go', timed = false })
	for c in line:gmatch('.') do
		table.insert(keys, { raw = c, timed = true })
	end
end

local function run(i)
	settle_key()
	local k = keys[i]
	if not k then
		return vim.defer_fn(finish, 500)
	end
	if k.timed then
		key_t = hrtime()
	end
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k.raw, true, false, true), 'mt', false)
	vim.defer_fn(function()
		run(i + 1)
	end, KEY_MS)
end

-- Let KoalaVim load and the language server index before typing
vim.defer_fn(function()
	hook_engine()
	vim.wait(20000, function()
		return #vim.lsp.get_clients({ bufnr = 0 }) > 0
	end)
	vim.defer_fn(function()
		run(1)
	end, 5000)
end, 2000)
