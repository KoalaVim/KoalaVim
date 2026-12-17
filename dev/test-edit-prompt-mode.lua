-- The light start for `kv --edit-prompt`: the `edit-prompt` mode (opens the file as a prompt buffer, fires
-- `KoalaEditPromptReady`), `KoalaVim.spec` making every plugin outside `ai.edit_prompt.eager` lazy
-- without its events (keys, cmd and ft stay), and `bridge.editor_pane()` reading `bridge.json`.
--
--   nvim --headless -u NONE -l dev/test-edit-prompt-mode.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
package.loaded['KoalaVim.health'] = { error = function() end, warn = function() end } -- needs fidget

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')

-------------------------------------------------------------------------- bridge.editor_pane()
do
	vim.env.AGENTS_BRIDGE_DIR = tmp
	local bridge = require('KoalaVim.utils.ai.bridge')
	local function with(json)
		if json then
			vim.fn.writefile({ json }, tmp .. '/bridge.json')
		else
			vim.fn.delete(tmp .. '/bridge.json')
		end
		return bridge.editor_pane()
	end
	local function same(pane, direction, size, what)
		assert(pane.direction == direction and pane.size == size, what .. ': ' .. vim.inspect(pane))
	end
	same(with(nil), 'right', 0.5, 'no bridge.json')
	same(with('{"port":1,"token":"t"}'), 'right', 0.5, 'no editor_pane (an older bridge)')
	same(with('{"port":1,"token":"t","editor_pane":{"direction":"down","size":0.35}}'), 'down', 0.35, 'present')
	same(with('{"port":1,"token":"t","editor_pane":{"direction":"left","size":0.3}}'), 'right', 0.3, 'invalid direction')
	same(with('{"port":1,"token":"t","editor_pane":{"direction":"down","size":1.5}}'), 'down', 0.5, 'invalid size')
	same(with('{"port":1,"token":"t","editor_pane":3}'), 'right', 0.5, 'not an object')
	print('bridge.editor_pane: defaults and bridge.json settings')
end

-------------------------------------------------------------------------- KoalaVim.spec
do
	-- a fake plugin directory for the import, and lazy's `lsmod` over it
	local specs_dir = tmp .. '/specs'
	vim.fn.mkdir(specs_dir, 'p')
	vim.fn.writefile({
		'return {',
		"  { 'o/eager-theme.nvim', lazy = false, priority = 1000 },",
		"  { 'o/on-event.nvim', event = 'VeryLazy', opts = {} },",
		"  { 'o/keyed.nvim', event = { 'BufReadPre' }, keys = { { '<leader>x', function() end } }, cmd = 'Keyed' },",
		"  { 'o/by-ft.nvim', ft = 'rust', lazy = false },",
		"  { 'o/with-deps.nvim', event = 'InsertEnter', dependencies = { 'o/dep-a', { 'o/dep-b', event = 'VeryLazy' } } },",
		"  'o/bare.nvim',",
		'}',
	}, specs_dir .. '/a.lua')
	vim.fn.writefile({ "return { { 'KoalaVim/KoalaVim', priority = 9999999 }, { 'o/user-listed.nvim', event = 'VeryLazy' } }" }, specs_dir .. '/b.lua')
	package.preload['lazy.core.util'] = function()
		return {
			lsmod = function(module, cb)
				if module == 'KoalaVim.plugins' then
					for _, f in ipairs({ 'a', 'b' }) do
						cb('fake.' .. f, specs_dir .. '/' .. f .. '.lua')
					end
				end
			end,
		}
	end

	local function build(env_conf)
		package.loaded['KoalaVim.spec'] = nil
		vim.env.KOALA_KVIM_CONF = env_conf or (tmp .. '/none.kvim.conf')
		vim.env.KOALA_ENV_KVIM_CONF = nil
		return dofile(vim.fn.getcwd() .. '/lua/KoalaVim/spec.lua')
	end
	local function plugin(list, name)
		for _, item in ipairs(list) do
			if type(item) == 'table' then
				if type(item[1]) == 'string' then
					if item[1]:match('[^/]+$') == name then
						return item
					end
				else
					local found = plugin(item, name)
					if found then
						return found
					end
				end
			end
		end
	end
	local function imported(spec)
		local out = {}
		for _, item in ipairs(spec) do
			if type(item.import) == 'function' then
				table.insert(out, item.import())
			end
		end
		return out
	end

	-- not in the mode: the spec is the plain import list
	vim.env.KOALA_MODE = nil
	local plain = build()
	assert(plain[1].import == 'KoalaVim.plugins' and plain[1][1] == 'KoalaVim/KoalaVim', vim.inspect(plain[1]))

	vim.env.KOALA_MODE = 'edit-prompt'
	local light = build()
	assert(light[1][1] == 'KoalaVim/KoalaVim' and light[1].import == nil, 'the KoalaVim plugin itself stays as it is')
	assert(type(light[2].import) == 'function' and light[2].name, 'imports are loaded through the light loader')
	local got = imported(light)

	local ev = plugin(got, 'on-event.nvim')
	assert(ev.lazy == true and ev.event == nil and ev.opts, 'event dropped, the rest kept: ' .. vim.inspect(ev))
	local keyed = plugin(got, 'keyed.nvim')
	assert(keyed.lazy == true and keyed.event == nil and keyed.keys and keyed.cmd == 'Keyed', 'keys and cmd stay: ' .. vim.inspect(keyed))
	local ft = plugin(got, 'by-ft.nvim')
	assert(ft.lazy == true and ft.ft == 'rust', 'lazy=false becomes lazy, ft stays: ' .. vim.inspect(ft))
	local deps = plugin(got, 'with-deps.nvim')
	assert(deps.lazy == true and deps.event == nil)
	assert(deps.dependencies[1].lazy == true and deps.dependencies[1][1] == 'o/dep-a', vim.inspect(deps.dependencies))
	assert(deps.dependencies[2].lazy == true and deps.dependencies[2].event == nil, vim.inspect(deps.dependencies))
	local bare = plugin(got, 'bare.nvim')
	assert(bare and bare.lazy == true, 'a bare string spec becomes lazy: ' .. vim.inspect(bare))
	assert(plugin(got, 'KoalaVim') and plugin(got, 'KoalaVim').lazy == nil, 'KoalaVim stays eager')
	-- the default eager list leaves the theme alone
	local theme = plugin(got, 'eager-theme.nvim')
	assert(theme.lazy == true, 'not in the default list: lazy') -- "eager-theme.nvim" is not a name in the default list

	-- `ai.edit_prompt.eager` in the user's .kvim.conf chooses what stays
	vim.fn.writefile({ '{"ai":{"edit_prompt":{"eager":["eager-theme.nvim","on-event.nvim"]}}}' }, tmp .. '/user.kvim.conf')
	local custom = imported(build(tmp .. '/user.kvim.conf'))
	local t2, e2, k2 = plugin(custom, 'eager-theme.nvim'), plugin(custom, 'on-event.nvim'), plugin(custom, 'keyed.nvim')
	assert(t2.lazy == false and t2.priority == 1000, 'eager: untouched ' .. vim.inspect(t2))
	assert(e2.event == 'VeryLazy' and e2.lazy == nil, 'eager keeps its event: ' .. vim.inspect(e2))
	assert(k2.lazy == true and k2.event == nil, 'others stay light')
	vim.env.KOALA_MODE = nil
	print('KoalaVim.spec: non-eager plugins lazy without events, keys/cmd/ft kept, eager list configurable')
end

-------------------------------------------------------------------------- the mode
do
	package.loaded['sidekick.cli.picker'] = { get = function() return {} end, opts = function() return {} end }
	package.loaded['KoalaVim'] = { conf = { ai = { mux = {} } } }
	local file = tmp .. '/prompt'
	vim.fn.writefile({ 'first', 'second' }, file)
	vim.env.KOALA_EDIT_PROMPT_FILE = file
	vim.env.KOALA_EDIT_PROMPT_AGENT = nil
	local ready = 0
	vim.api.nvim_create_autocmd('User', {
		pattern = 'KoalaEditPromptReady',
		callback = function()
			ready = ready + 1
		end,
	})
	require('KoalaVim.utils.modes').load('edit-prompt', 'ignored')
	local real = vim.uv.fs_realpath
	assert(real(vim.api.nvim_buf_get_name(0)) == real(file), vim.api.nvim_buf_get_name(0))
	assert(vim.bo.filetype == 'sidekick_koala_prompt', vim.bo.filetype)
	assert(vim.fn.maparg('<C-f>', 'i') ~= '' and vim.fn.maparg('<C-b>', 'n') ~= '', 'path pickers mapped')
	vim.api.nvim_feedkeys('', 'x', false) -- run the queued `G$a`
	local pos = vim.api.nvim_win_get_cursor(0)
	assert(pos[1] == 2 and pos[2] >= #'second' - 1, 'the cursor is at the end of the text: ' .. vim.inspect(pos))
	assert(ready == 1, 'KoalaEditPromptReady fires once')
	assert(#vim.api.nvim_get_autocmds({ group = 'KoalaPromptPane', event = 'QuitPre' }) == 1)

	-- no KOALA_EDIT_PROMPT_FILE: the file is the mode's argument
	local other = tmp .. '/other.md'
	vim.fn.writefile({ 'x' }, other)
	vim.env.KOALA_EDIT_PROMPT_FILE = nil
	local modes = require('KoalaVim.utils.modes')
	modes._modes['edit-prompt'](other)
	assert(real(vim.api.nvim_buf_get_name(0)) == real(other))
	print('edit-prompt mode: file opened as a prompt buffer, cursor at the end, ready event, pane wired')
end

print('Edit-prompt light start passed')
vim.cmd('qa!')
