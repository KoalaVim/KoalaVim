"""Exercise real Herdr split/popup proxy editors against an isolated server.

It also runs the agents-bridge path against a real `agents-bridge serve` (on PATH) in a temporary AGENTS_BRIDGE_DIR:
the agent pane's $EDITOR (the proxy) hands over to `agents-bridge editor`, Neovim answers editor.open in a Herdr
pane and fills the result back, with KoalaVim's client driver pressing Ctrl-G through `herdr pane send-keys`; and
with no Neovim subscribed for the agent the call falls back to the Neovim path.
"""
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import time

repo = pathlib.Path.cwd()
nvim = os.environ.get('SIDEKICK_NVIM') or shutil.which('nvim')
herdr = os.environ.get('HERDR_BIN_PATH') or shutil.which('herdr')
assert nvim and herdr, 'Provide nvim (SIDEKICK_NVIM) and herdr (HERDR_BIN_PATH)'
original_split = os.environ.get('KOALA_TEST_SPLIT', 'right')
assert original_split in ('right', 'down')


def wait_for(check, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(.03)
    raise AssertionError('Timed out waiting for the editor lifecycle')


with tempfile.TemporaryDirectory(prefix='kv-mux-', dir='/tmp') as directory:
    root = pathlib.Path(directory)
    config = root / 'herdr.toml'
    config.write_text('onboarding = false\n[terminal]\ndefault_shell = "/bin/sh"\n'
                      '[update]\nversion_check = false\nmanifest_check = false\n')
    env = dict(os.environ, HERDR_CONFIG_PATH=str(config), HERDR_SOCKET_PATH=str(root / 'herdr.sock'),
               XDG_CONFIG_HOME=str(root / 'config'), XDG_DATA_HOME=str(root / 'data'),
               XDG_STATE_HOME=str(root / 'state'), XDG_CACHE_HOME=str(root / 'cache'),
               NVIM_APPNAME='koala-mux-test',
               PATH=str(pathlib.Path(herdr).parent) + os.pathsep + os.environ['PATH'])
    for key in ('HERDR_ENV', 'HERDR_PANE_ID', 'NVIM'):
        env.pop(key, None)
    # An empty bridge state dir keeps the person's own bridge.json out of the proxy tests
    (root / 'run-none').mkdir()
    env['AGENTS_BRIDGE_DIR'] = str(root / 'run-none')
    env['KOALA_BRIDGE_LOG'] = str(root / 'koalavim-agents-bridge.log')  # not the person's nvim log dir
    agents_bridge = shutil.which('agents-bridge')
    assert agents_bridge, 'agents-bridge is not on PATH (`make install` in its repo)'
    run_dir = root / 'run'
    daemon = False
    log = open(root / 'herdr.log', 'w+')
    server = subprocess.Popen([herdr, 'server'], env=env, stdout=log, stderr=log)
    host = None

    def cli(*args):
        output = subprocess.check_output([herdr, *args], env=env, text=True, timeout=10)
        data = json.loads(output) if output.strip() else {"result": {}}
        assert 'error' not in data, data
        return data['result']

    try:
        wait_for(lambda: (root / 'herdr.sock').exists())
        workspace = cli('workspace', 'create', '--cwd', str(root), '--focus')
        host_pane = workspace['root_pane']['pane_id']
        agent = cli('pane', 'split', '--pane', host_pane, '--direction', original_split, '--focus')['pane']['pane_id']
        cli('pane', 'report-agent', agent, '--source', 'koala-test', '--agent', 'claude', '--state', 'idle')
        marker = root / 'child-finished'
        child_config = root / 'config/koala-mux-test/init.lua'
        child_config.parent.mkdir(parents=True)
        child_config.write_text('''assert(vim.g.koala_mux_editor)
assert(vim.env.NVIM == nil and vim.env.KOALA_MODE == nil and vim.env.KOALA_RESTART == nil)
-- Simulate slow plugin shutdown: applying the prompt must bypass this wait.
vim.api.nvim_create_autocmd('VimLeavePre', {callback = function() vim.wait(2500) end})
vim.defer_fn(function()
  assert(vim.bo.filetype == 'sidekick_koala_prompt')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {'edited in Herdr'})
  vim.fn.writefile({tostring(vim.fn.getpid())}, ''' + repr(str(marker)) + ''')
  vim.cmd.quit()
end, 500)
''')
        run_dir.mkdir()
        subprocess.run([agents_bridge, 'serve', '--detach'], env=dict(env, AGENTS_BRIDGE_DIR=str(run_dir)), check=True, timeout=15)
        daemon = True
        wait_for(lambda: (run_dir / 'bridge.json').exists())
        host_init = root / 'host.lua'
        host_init.write_text('vim.opt.rtp:prepend(' + repr(str(repo)) + ')\n' +
                             'vim.opt.rtp:prepend(' + repr(str(repo.parent / 'sidekick.nvim')) + ')\n' + '''
local defaults = vim.json.decode(table.concat(vim.fn.readfile(vim.api.nvim_get_runtime_file('default_kvim.conf', false)[1]), '\\n'))
package.loaded['KoalaVim'] = {conf = defaults}
-- the bridge test's agent: a Herdr pane of its own that this Neovim hosts
if vim.env.KOALA_TEST_AGENT_PANE then
  package.loaded['sidekick.cli.session'] = { _attached = { s = { backend = 'herdr', herdr_pane_id = vim.env.KOALA_TEST_AGENT_PANE } } }
  require('KoalaVim.utils.ai.bridge_editor').setup({ force = true })
end
local general = require('KoalaVim.utils.ai.general')
for i = 1, 100 do
  local name = debug.getupvalue(general.open_editor_file, i)
  if not name then break end
  if name == 'setup_prompt_split' then
    debug.setupvalue(general.open_editor_file, i, function(buf, win)
      vim.defer_fn(function()
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, {'edited in host'})
        vim.api.nvim_win_close(win, true)
      end, 500)
    end)
    break
  end
end
''')
        host_env = dict(env, HERDR_PANE_ID=host_pane, HERDR_ENV='1', KOALA_MODE='ai', KOALA_RESTART='1')
        host_env.update(AGENTS_BRIDGE_DIR=str(run_dir), KOALA_TEST_AGENT_PANE=agent)
        socket = str(root / 'nvim.sock')
        host = subprocess.Popen([nvim, '--headless', '-u', str(host_init), '--listen', socket],
                                env=host_env, stdout=log, stderr=log)
        wait_for(lambda: pathlib.Path(socket).exists())
        for layout, was_zoomed in (('pane-right', True), ('pane-down', False),
                                   ('floating', True), ('floating', False)):
            if marker.exists():
                marker.unlink()
            expression = "luaeval(\"(function() require('KoalaVim').conf.ai.mux.editor = '" + layout + "'; return true end)()\")"
            subprocess.run([nvim, '--server', socket, '--remote-expr', expression], check=True,
                           capture_output=True, timeout=10)
            cli('pane', 'zoom', agent, '--on' if was_zoomed else '--off')
            cli('pane', 'resize', '--pane', host_pane, '--direction', original_split, '--amount', '0.07')
            before = cli('pane', 'layout', '--pane', agent)['layout']
            prompt = root / (layout + " ' prompt.txt")
            prompt.write_text('original')
            proxy_env = dict(env, NVIM=socket, SIDEKICK_NVIM=nvim, HERDR_PANE_ID=agent)
            proxy = subprocess.Popen([str(repo / 'bin/sidekick-editor-proxy-gedit'), str(prompt)], env=proxy_env)
            try:
                def host_is_small():
                    current = cli('pane', 'layout', '--pane', host_pane)['layout']
                    pane = next(p for p in current['panes'] if p['pane_id'] == host_pane)
                    dimension = 'width' if original_split == 'right' else 'height'
                    return pane['rect'][dimension] <= current['area'][dimension] * .12
                wait_for(host_is_small)
                assert proxy.wait(timeout=15) == 0
                release_delay = time.time() - marker.stat().st_mtime
                assert release_delay < 1.5, ('Agent waited for editor shutdown', release_delay)
            finally:
                if proxy.poll() is None:
                    proxy.kill()
                    proxy.wait()

            assert prompt.read_text() == 'edited in Herdr\n', layout
            assert int(marker.read_text()) != host.pid
            def layout_restored():
                after = cli('pane', 'layout', '--pane', agent)['layout']
                return (len(after['panes']) == 2 and after['zoomed'] == was_zoomed
                        and after['focused_pane_id'] == agent
                        and len(after['splits']) == len(before['splits'])
                        and all(old['id'] == restored['id'] and abs(old['ratio'] - restored['ratio']) < .00001
                                for old, restored in zip(before['splits'], after['splits'])))
            wait_for(layout_restored)
            close_delay = time.time() - marker.stat().st_mtime
            assert close_delay < 1.5, ('Pane close waited for editor shutdown', close_delay)
            cli('pane', 'swap', '--source-pane', host_pane, '--target-pane', agent)
            assert host.poll() is None
            print(f'{layout}: agent released in {release_delay:.3f}s; pane closed and layout restored in {close_delay:.3f}s')
        # The agent pane's $EDITOR is the proxy; bridge.json names the `agents-bridge editor` it hands over to
        bridged = dict(env, NVIM=socket, SIDEKICK_NVIM=nvim, HERDR_PANE_ID=agent,
                       AGENTS_BRIDGE_DIR=str(run_dir))
        proxy_bin = str(repo / 'bin/sidekick-editor-proxy-gedit')
        wait_for(lambda: subprocess.check_output(
            [nvim, '--server', socket, '--remote-expr', "luaeval(\"require('KoalaVim.utils.ai.bridge').connected()\")"],
            text=True).strip() in ('v:true', 'true', '1'))
        time.sleep(.3)
        subprocess.run([nvim, '--server', socket, '--remote-expr',
                        "luaeval(\"(function() require('KoalaVim').conf.ai.mux.editor = 'pane-right'; return true end)()\")"],
                       check=True, capture_output=True, timeout=10)
        marker.unlink(missing_ok=True)
        cli('pane', 'zoom', agent, '--off')
        before = cli('pane', 'layout', '--pane', agent)['layout']
        box = root / 'claude-prompt-bridge.md'
        box.write_text('original')
        subprocess.run([proxy_bin, str(box)], env=bridged, check=True, timeout=15)
        assert box.read_text() == 'original'  # announced; the text comes back on the next call
        wait_for(lambda: marker.exists())
        wait_for(lambda: (lambda after: len(after['panes']) == 2 and after['focused_pane_id'] == agent
                          and len(after['splits']) == len(before['splits']))(cli('pane', 'layout', '--pane', agent)['layout']))
        time.sleep(.4)  # the fill reaches the bridge, which presses Ctrl-G in the agent pane
        second = root / 'claude-prompt-bridge-2.md'
        second.write_text('stale')
        subprocess.run([proxy_bin, str(second)], env=bridged, check=True, timeout=15)
        assert second.read_text() == 'edited in Herdr', repr(second.read_text())
        print('bridge: editor.open -> Herdr pane editor -> agent.fill -> Ctrl-G -> text written on the next $EDITOR call')
        # no Neovim subscribed for the agent: agents-bridge editor falls back to the proxy's Neovim path
        subprocess.run([nvim, '--server', socket, '--remote-expr',
                        "luaeval(\"(function() require('KoalaVim.utils.ai.bridge').set_subscriptions({}); return true end)()\")"],
                       check=True, capture_output=True, timeout=10)
        time.sleep(.3)
        subprocess.run([nvim, '--server', socket, '--remote-expr',
                        "luaeval(\"(function() require('KoalaVim').conf.ai.mux.editor = false; return true end)()\")"],
                       check=True, capture_output=True, timeout=10)
        fallback = root / 'bridge-fallback.txt'
        fallback.write_text('original')
        subprocess.run([proxy_bin, str(fallback)], env=bridged, check=True, timeout=15)
        assert fallback.read_text() == 'edited in host\n', repr(fallback.read_text())
        print('bridge: with no subscriber the call falls back to the Neovim path')
        # Disabling the option keeps the in-host editor. If Herdr rejects an
        # enabled editor (the linked plugin was removed), fall back there too.
        cli('plugin', 'unlink', 'koalavim-editor')
        for setting in ('false', "'floating'"):
            expression = "luaeval(\"(function() require('KoalaVim').conf.ai.mux.editor = " + setting + "; return true end)()\")"
            subprocess.run([nvim, '--server', socket, '--remote-expr', expression], check=True,
                           capture_output=True, timeout=10)
            prompt = root / ('host-' + setting.replace("'", '') + '.txt')
            prompt.write_text('original')
            before = cli('pane', 'layout', '--pane', agent)['layout']
            subprocess.run([str(repo / 'bin/sidekick-editor-proxy-gedit'), str(prompt)],
                           env=proxy_env, check=True, timeout=15)
            assert prompt.read_text() == 'edited in host\n'
            after = cli('pane', 'layout', '--pane', agent)['layout']
            for old, restored in zip(before['splits'], after['splits']):
                assert old['id'] == restored['id'] and abs(old['ratio'] - restored['ratio']) < .00001
            assert host.poll() is None
            print(setting + ': host editor completed successfully')
    except Exception:
        log.flush()
        print((root / 'herdr.log').read_text())
        try:
            panes = cli('pane', 'list')
            print(panes)
            for pane in panes.get('panes', []):
                print(subprocess.check_output([herdr, 'pane', 'read', pane['pane_id'], '--source', 'recent', '--lines', '30'], env=env, text=True))
        except Exception as error:
            print(error)
        raise
    finally:
        if host:
            host.terminate()
            host.communicate(timeout=5)
        if daemon:
            subprocess.run([agents_bridge, 'stop'], env=dict(env, AGENTS_BRIDGE_DIR=str(run_dir)), timeout=15)
        server.terminate()
        server.wait(timeout=10)
        log.close()
