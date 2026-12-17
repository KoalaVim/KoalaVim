"""Exercise the herdr-app proxy editor (ai.mux.editor) against a fake `herdr-app`.

A real host Neovim opens the editor; the fake app logs each command and, for
pane.split, starts the real editor.sh with the env it was given (as herdr-core
would). The child Neovim edits the prompt and quits; the test checks the prompt,
the proxy FIFO and the app commands: split off the agent, minimize the host, then
give its size back and focus (and re-zoom) the agent.

    python3 dev/test-app-editor.py

It also runs the agents-bridge path against a real `agents-bridge serve` (on PATH) in a temporary AGENTS_BRIDGE_DIR:
the proxy hands the agent's $EDITOR call to `agents-bridge editor`, Neovim answers `editor.open` through this app
editor and fills the result back, and the bridge's built-in herdr-app driver presses Ctrl-G through the fake app.
"""
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import time

repo = pathlib.Path(__file__).resolve().parent.parent
nvim = os.environ.get('SIDEKICK_NVIM') or shutil.which('nvim')
assert nvim, 'Provide nvim (SIDEKICK_NVIM)'

FAKE_APP = r'''#!/usr/bin/env python3
import json, os, subprocess, sys
root = os.environ['FAKE_APP_ROOT']
with open(os.path.join(root, 'app.log'), 'a') as log:
    log.write(json.dumps(sys.argv[1:]) + '\n')
if sys.argv[1] == 'ls':
    terms = [
        {'terminal': 't1', 'pane': 'p1', 'zoomed': False, 'minimized': False},
        {'terminal': 't2', 'pane': 'p2', 'zoomed': True, 'minimized': False},
    ]
    print(json.dumps({'spaces': [{'tabs': [{'id': 'tb1', 'terminals': terms}]}]}))
elif sys.argv[1:3] == ['do', 'pane.split']:
    args = json.loads(sys.argv[3])
    env = dict(os.environ, **args['env'], HC_TERMINAL_ID='t3')
    for key in ('NVIM', 'HERDR_PANE_ID'):
        env.pop(key, None)
    out = open(os.path.join(root, 'editor.log'), 'w')
    subprocess.Popen(args['argv'], env=env, cwd=args['folder'], stdout=out, stderr=out,
                     stdin=subprocess.DEVNULL, start_new_session=True)
    print(json.dumps({'ok': True, 'terminal': 't3'}))
else:
    print(json.dumps({'ok': True}))
'''

CHILD_INIT = '''assert(vim.g.koala_mux_editor)
assert(vim.env.KOALA_EDITOR_MODULE == 'KoalaVim.utils.ai.app_editor')
vim.defer_fn(function()
  vim.cmd('stopinsert')
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { 'edited in the app editor' })
  vim.cmd('wq')
end, 200)
'''

HOST_INIT = '''vim.opt.rtp:prepend(vim.env.KOALA_REPO)
package.loaded['KoalaVim.utils.ai.general'] = {
  focus_after_edit = function() return true end,
  open_pane_editor = function(file, pipe, caller, on_close)
    return require('KoalaVim.utils.ai.app_editor').open(file, pipe, caller, 'pane-down', on_close)
  end,
}
package.loaded['KoalaVim'] = { conf = { ai = { mux = { editor = 'pane-down', editor_size = 30 } } } }
-- the agent the bridge test edits for: a terminal of its own beside this Neovim (t1)
package.loaded['sidekick.cli.session'] = { _attached = { s = { backend = 'herdr_app', hc_terminal = 't2' } } }
if vim.env.AGENTS_BRIDGE_DIR then
  require('KoalaVim.utils.ai.bridge_editor').setup({ force = true })
end
'''


def wait_for(check, what, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(.05)
    raise AssertionError('Timed out waiting for ' + what)


def remote(sock, env, expr):
    return subprocess.check_output([nvim, '--headless', '--server', sock, '--remote-expr', expr],
                                   env=env, text=True, timeout=10).strip()


def bridge_path(root, sock, env, run_dir):
    """The agent (terminal t2) presses Ctrl-G: `agents-bridge editor` reaches the bridge, which announces
    editor.open to this Neovim; the app editor edits it and closing sends agent.fill, which the
    bridge delivers through the agent's next `mdp editor` call after pressing Ctrl-G."""
    # the agent's $EDITOR is the proxy; bridge.json names the `agents-bridge editor` it hands over to
    editor = repo / 'bin/sidekick-editor-proxy-gedit'
    assert 'editor' in json.loads((run_dir / 'bridge.json').read_text())
    agent_env = dict(env, HC_TERMINAL_ID='t2')
    agent_env.pop('NVIM', None)
    wait_for(lambda: remote(sock, env, "luaeval('require(\"KoalaVim.utils.ai.bridge\").connected()')") in ('v:true', 'true', '1'),
             'the bridge connection')
    time.sleep(.3)  # the subscription follows the connection
    (root / 'app.log').unlink(missing_ok=True)
    box = root / 'claude-prompt-bridge.md'
    box.write_text('box text')
    # the first call announces the edit and returns at once, leaving the file as it was
    subprocess.run([str(editor), str(box)], env=agent_env, check=True, timeout=15)
    assert box.read_text() == 'box text'

    def log():
        path = root / 'app.log'
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def pressed():
        return any(c[:2] == ['do', 'terminal.send_key'] and json.loads(c[2]) == {'terminal': 't2', 'keys': 'ctrl-g'}
                   for c in log())
    wait_for(lambda: any(c[:2] == ['do', 'pane.split'] for c in log()), 'the app editor split')
    wait_for(pressed, 'the bridge pressing Ctrl-G for the filled text')
    # the agent's next $EDITOR call is handed the edited prompt
    second = root / 'claude-prompt-bridge-2.md'
    second.write_text('stale')
    subprocess.run([str(editor), str(second)], env=agent_env, check=True, timeout=15)
    assert second.read_text() == 'box text\nedited in the app editor', repr(second.read_text())
    print('ok: bridge: editor.open -> app editor -> agent.fill -> Ctrl-G -> text written on the next $EDITOR call')


with tempfile.TemporaryDirectory(prefix='kv-app-', dir='/tmp') as directory:
    root = pathlib.Path(directory)
    bin_dir = root / 'bin'
    bin_dir.mkdir()
    fake = bin_dir / 'herdr-app'
    fake.write_text(FAKE_APP)
    fake.chmod(0o755)
    config = root / 'config/koala-app-test'
    config.mkdir(parents=True)
    # The host's config is what the child starts with (stdpath('config')/init.lua).
    (config / 'init.lua').write_text(
        "if vim.g.koala_mux_editor then\n" + CHILD_INIT + "else\n" + HOST_INIT + "end\n")
    env = dict(os.environ, FAKE_APP_ROOT=str(root), KOALA_REPO=str(repo), HC_TERMINAL_ID='t1',
               PATH=str(bin_dir) + os.pathsep + os.environ['PATH'], NVIM_APPNAME='koala-app-test',
               XDG_CONFIG_HOME=str(root / 'config'), XDG_DATA_HOME=str(root / 'data'),
               XDG_STATE_HOME=str(root / 'state'), XDG_CACHE_HOME=str(root / 'cache'))
    for key in ('NVIM', 'HERDR_PANE_ID', 'KOALA_KVIM_CONF', 'KOALA_ENV_KVIM_CONF'):
        env.pop(key, None)
    # A bridge of its own in a temporary state dir keeps the person's own bridge.json out of the tests
    run_dir = root / 'run'
    run_dir.mkdir()
    agents_bridge = shutil.which('agents-bridge')
    assert agents_bridge, 'agents-bridge is not on PATH (`make install` in its repo)'
    env['AGENTS_BRIDGE_DIR'] = str(run_dir)
    env['KOALA_BRIDGE_LOG'] = str(root / 'koalavim-agents-bridge.log')  # not the person's nvim log dir
    subprocess.run([agents_bridge, 'serve', '--detach'], env=env, check=True, timeout=15)
    wait_for(lambda: (run_dir / 'bridge.json').exists(), 'the bridge')
    sock = str(root / 'host.sock')
    host = subprocess.Popen([nvim, '--headless', '--listen', sock], env=env)
    try:
        wait_for(lambda: os.path.exists(sock), 'the host Neovim')
        prompt = root / 'prompt.md'
        prompt.write_text('hello\n')
        pipe = root / 'proxy.fifo'
        os.mkfifo(pipe)
        expr = ("luaeval('require(\"KoalaVim.utils.ai.app_editor\").open(_A[1], _A[2], \"t2\", \"pane-down\")', "
                f"['{prompt}', '{pipe}'])")
        opened = subprocess.check_output([nvim, '--headless', '--server', sock, '--remote-expr', expr],
                                         env=env, text=True, timeout=10).strip()
        assert opened in ('v:true', 'true', '1'), opened
        # The proxy blocks on the FIFO until the editor closes.
        with open(pipe) as f:
            assert f.read().strip() == 'done'
        assert prompt.read_text() == 'hello\nedited in the app editor\n', prompt.read_text()

        def log():
            return [json.loads(line) for line in (root / 'app.log').read_text().splitlines()]

        wait_for(lambda: any(c[:2] == ['do', 'pane.zoom'] for c in log()), 'the agent zoom back')
        calls = [(c[1], json.loads(c[2])) if c[0] == 'do' else (c[0], None) for c in log()]
        names = [n for n, _ in calls]
        split = dict(calls)['pane.split']
        assert split['pane'] == 'p2' and split['direction'] == 'down' and split['size'] == 0.3, split
        minimize = [a for n, a in calls if n == 'pane.minimize']
        assert minimize == [{'pane': 'p1', 'mode': 'on'}, {'terminal': 't1', 'mode': 'off'}], minimize
        assert names.index('pane.split') < names.index('pane.minimize'), names
        focus = [a for n, a in calls if n == 'pane.focus']
        assert focus == [{'terminal': 't2'}], focus
        zoom = [a for n, a in calls if n == 'pane.zoom']
        assert zoom == [{'pane': 'p2', 'mode': 'on'}], zoom
        print('ok: herdr-app proxy editor', names)

        # Claude's handoff: an on_close callback replaces the FIFO release.
        (root / 'app.log').unlink()
        scratch = root / 'claude-prompt-1.md'
        scratch.write_text('hi\n')
        pipe2 = root / 'proxy2.fifo'
        os.mkfifo(pipe2)
        reader = os.open(pipe2, os.O_RDONLY | os.O_NONBLOCK)
        expr = ("luaeval('require(\"KoalaVim.utils.ai.app_editor\").open(_A[1], _A[2], \"t2\", \"pane-down\", "
                "function() vim.g.closed = vim.fn.readfile(_A[1]) end)', "
                f"['{scratch}', '{pipe2}'])")
        opened = subprocess.check_output([nvim, '--headless', '--server', sock, '--remote-expr', expr],
                                         env=env, text=True, timeout=10).strip()
        assert opened in ('v:true', 'true', '1'), opened

        def closed():
            return subprocess.check_output([nvim, '--headless', '--server', sock, '--remote-expr',
                                            "json_encode(get(g:, 'closed', v:null))"], env=env, text=True).strip()

        wait_for(lambda: closed() != 'null', 'on_close')
        assert json.loads(closed()) == ['hi', 'edited in the app editor'], closed()
        time.sleep(.3)
        assert os.read(reader, 100) == b'', 'the FIFO was written'
        os.close(reader)
        print('ok: herdr-app editor hands Claude prompts back through on_close')

        bridge_path(root, sock, env, run_dir)
    finally:
        host.terminate()
        host.wait(5)
        subprocess.run([agents_bridge, 'stop'], env=env, timeout=15)
