-- Measures blink.cmp: how long each source takes to answer, how long fuzzy
-- matching and the menu take, and the latency from a keystroke to the menu.
local M = {}

local MAX_SAMPLES = 2000
local hrtime = vim.uv.hrtime

local running = false
local patched = false
local key_ns = vim.api.nvim_create_namespace('koala_completion_profiler')

---@type table<string, number[]> metric name -> durations in ms
local samples = {}
---@type table<string, integer>
local counters = {}
local last_key_ns = nil

local function record(name, ms)
	local list = samples[name]
	if not list then
		list = {}
		samples[name] = list
	end
	if #list >= MAX_SAMPLES then
		table.remove(list, 1)
	end
	list[#list + 1] = ms
end

local function count(name)
	counters[name] = (counters[name] or 0) + 1
end

local function since(t0)
	return (hrtime() - t0) / 1e6
end

-- Patch blink once; the wrappers record only while running
local function patch()
	if patched then
		return
	end
	patched = true

	-- Source fetches: from the request to the source's first answer
	local provider_list = require('blink.cmp.sources.lib.provider.list')
	local orig_new, orig_append = provider_list.new, provider_list.append
	local pending_t0
	provider_list.new = function(provider, ...)
		pending_t0 = hrtime()
		local self = orig_new(provider, ...)
		self._koala_t0 = self._koala_t0 or pending_t0
		return self
	end
	provider_list.append = function(self, response)
		if running and not self.has_completed then
			local t0 = self._koala_t0 or pending_t0
			self._koala_t0 = t0
			record('source: ' .. self.provider.id, since(t0))
			count('fetch: ' .. self.provider.id)
		end
		return orig_append(self, response)
	end

	-- Cached answers, served without asking the source again
	local provider = require('blink.cmp.sources.lib.provider')
	local orig_get = provider.get_completions
	provider.get_completions = function(self, context, on_items)
		if running then
			count('request: ' .. self.id)
		end
		return orig_get(self, context, on_items)
	end

	-- Fuzzy matching + sorting
	local list = require('blink.cmp.completion.list')
	local orig_fuzzy = list.fuzzy
	list.fuzzy = function(...)
		local t0 = hrtime()
		local items = orig_fuzzy(...)
		if running then
			record('fuzzy+sort', since(t0))
		end
		return items
	end

	-- Updating the list and drawing the menu, and keystroke -> menu
	local orig_show = list.show
	list.show = function(...)
		local t0 = hrtime()
		local ret = orig_show(...)
		if running then
			record('list update+render', since(t0))
			if last_key_ns then
				record('keystroke -> menu', (hrtime() - last_key_ns) / 1e6)
				last_key_ns = nil
			end
		end
		return ret
	end
end

function M.start()
	patch()
	running = true
	vim.on_key(function(_, typed)
		if typed == nil or typed == '' then
			return
		end
		local mode = vim.api.nvim_get_mode().mode
		if mode:sub(1, 1) == 'i' or mode:sub(1, 1) == 'c' then
			last_key_ns = hrtime()
		end
	end, key_ns)
end

function M.stop()
	running = false
	vim.on_key(nil, key_ns)
end

function M.reset()
	samples, counters, last_key_ns = {}, {}, nil
end

function M.is_running()
	return running
end

local function percentile(sorted, p)
	if #sorted == 0 then
		return 0
	end
	return sorted[math.max(1, math.ceil(#sorted * p))]
end

---@return table<string, {n: integer, avg: number, p50: number, p95: number, max: number}>
function M.stats()
	local out = {}
	for name, list in pairs(samples) do
		local sorted = vim.deepcopy(list)
		table.sort(sorted)
		local sum = 0
		for _, v in ipairs(sorted) do
			sum = sum + v
		end
		out[name] = {
			n = #sorted,
			avg = sum / #sorted,
			p50 = percentile(sorted, 0.5),
			p95 = percentile(sorted, 0.95),
			max = sorted[#sorted],
		}
	end
	return out
end

function M.counters()
	return vim.deepcopy(counters)
end

---@return string[]
function M.report_lines()
	local stats = M.stats()
	local names = vim.tbl_keys(stats)
	-- Overall latency first, then blink internals, then sources by slowest p95
	local order = { ['keystroke -> menu'] = 1, ['list update+render'] = 2, ['fuzzy+sort'] = 3 }
	table.sort(names, function(a, b)
		local oa, ob = order[a] or 9, order[b] or 9
		if oa ~= ob then
			return oa < ob
		end
		return stats[a].p95 > stats[b].p95
	end)

	local lines = {
		string.format('Completion profile (%s)', running and 'recording' or 'stopped'),
		'',
		string.format('%-28s %6s %8s %8s %8s %8s %9s', 'metric (ms)', 'n', 'avg', 'p50', 'p95', 'max', 'cache hit'),
		string.rep('-', 81),
	}
	for _, name in ipairs(names) do
		local s = stats[name]
		local hit = ''
		local id = name:match('^source: (.+)$')
		if id and counters['request: ' .. id] then
			local requests = counters['request: ' .. id]
			hit = string.format('%d%%', math.floor(100 * (1 - (counters['fetch: ' .. id] or 0) / requests) + 0.5))
		end
		lines[#lines + 1] =
			string.format('%-28s %6d %8.2f %8.2f %8.2f %8.2f %9s', name, s.n, s.avg, s.p50, s.p95, s.max, hit)
	end
	if #names == 0 then
		lines[#lines + 1] = 'No samples yet: type in insert or cmdline mode while recording.'
	end
	return lines
end

function M.report()
	local lines = M.report_lines()
	vim.cmd('botright new')
	local buf = vim.api.nvim_get_current_buf()
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].buftype = 'nofile'
	vim.bo[buf].bufhidden = 'wipe'
	vim.bo[buf].modifiable = false
	vim.api.nvim_win_set_height(0, math.min(#lines + 1, 25))
	vim.keymap.set('n', 'q', '<cmd>close<CR>', { buffer = buf, nowait = true })
end

return M
