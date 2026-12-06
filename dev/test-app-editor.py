"""Exercise the herdr-app proxy editor (ai.mux.editor) against a fake `herdr-app`.

A real host Neovim opens the editor; the fake app logs each command and, for
pane.split, starts the real editor.sh with the env it was given (as herdr-core
would). The child Neovim edits the prompt and quits; the test checks the prompt,
the proxy FIFO and the app commands: split off the agent, minimize the host, then
give its size back and focus (and re-zoom) the agent.

    python3 dev/test-app-editor.py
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
package.loaded['KoalaVim.utils.ai.general'] = { focus_after_edit = function() return true end }
package.loaded['KoalaVim'] = { conf = { ai = { mux = { editor = 'pane-down', editor_size = 30 } } } }
'''


def wait_for(check, what, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(.05)
    raise AssertionError('Timed out waiting for ' + what)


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
    finally:
        host.terminate()
        host.wait(5)
