local usercmd = require('KoalaVim.utils.cmd')

local actions = { 'start', 'stop', 'reset', 'report' }

usercmd.create('CompletionProfiler', 'Completion: profile blink.cmp latency (start|stop|reset|report)', function(args)
	local profiler = require('KoalaVim.utils.completion_profiler')
	local action = args.fargs[1] or (profiler.is_running() and 'report' or 'start')
	if not vim.tbl_contains(actions, action) then
		vim.notify('CompletionProfiler: unknown action ' .. action, vim.log.levels.ERROR)
		return
	end
	profiler[action]()
	if action ~= 'report' then
		vim.notify('CompletionProfiler: ' .. action)
	end
end, {
	nargs = '?',
	complete = function()
		return actions
	end,
})
