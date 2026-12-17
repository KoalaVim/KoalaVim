import json, os, pathlib, shlex, shutil, subprocess, tempfile, time
nvim = os.environ.get('SIDEKICK_NVIM') or shutil.which('nvim')
assert nvim, 'Set SIDEKICK_NVIM or add nvim to PATH'
proxy = str(pathlib.Path('bin/sidekick-editor-proxy-gedit').resolve())
with tempfile.TemporaryDirectory(prefix='proxy-test-') as d:
    root = pathlib.Path(d)
    socket = str(root / 'nvim.sock')
    target = root / "prompt with 'quotes.txt"
    target.write_text('original')
    init = root / 'init.lua'
    sidekick = str(pathlib.Path('../sidekick.nvim').resolve())
    init.write_text('vim.opt.rtp:prepend(' + repr(sidekick) + ')\n' + '''package.preload['KoalaVim.utils.ai.general'] = function()
      return { open_editor_file = function(file, pipe, pane)
        assert(pane == 'test-pane')
        vim.schedule(function()
          vim.fn.writefile({'edited'}, file)
          vim.system({'sh', '-c', 'echo done > ' .. vim.fn.shellescape(pipe)})
        end)
        return ''
      end }
    end
    ''')
    host_env = dict(os.environ, XDG_CACHE_HOME=str(root / 'cache'), HERDR_SOCKET_PATH=str(root / 'herdr.sock'), HC_TERMINAL_SOCKET=str(root / 'hc.sock'))
    server = subprocess.Popen([nvim, '--headless', '-u', str(init), '--listen', socket], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=host_env)
    try:
        for _ in range(100):
            if pathlib.Path(socket).exists(): break
            time.sleep(.02)
        # An empty bridge state dir: the person's own bridge.json must not route these through the bridge
        run_dir = root / 'run'
        run_dir.mkdir()
        env = dict(os.environ, NVIM=socket, SIDEKICK_NVIM=nvim, HERDR_PANE_ID='test-pane', PATH='/usr/bin:/bin',
                   AGENTS_BRIDGE_DIR=str(run_dir))
        subprocess.run([proxy, str(target)], env=env, check=True, timeout=10)
        assert target.read_text() == 'edited\n'
        # Publish through the actual backend, then reuse the agent's stale environment.
        subprocess.run([nvim, '--server', socket, '--remote-expr',
                        "luaeval(\"require('sidekick.cli.session.herdr').publish_editor_host({herdr_pane_id='test-pane'})\")"],
                       check=True, capture_output=True, timeout=10)
        env.update(XDG_CACHE_HOME=host_env['XDG_CACHE_HOME'], HERDR_SOCKET_PATH=host_env['HERDR_SOCKET_PATH'],
                   NVIM=str(root / 'dead-host.sock'), SIDEKICK_NVIM='/missing/old/nvim')
        target.write_text('before reattach')
        subprocess.run([proxy, str(target)], env=env, check=True, timeout=10)
        assert target.read_text() == 'edited\n'
        print('Proxy RPC, FIFO completion and reattachment with stale socket/executable passed')
        # herdr-app: the agent's core terminal (HC_TERMINAL_ID) names the caller and its host file.
        app_env = {k: v for k, v in os.environ.items() if not k.startswith('HERDR_')}
        app_env.update(AGENTS_BRIDGE_DIR=str(run_dir), NVIM=str(root / 'dead-host.sock'), SIDEKICK_NVIM='/missing/old/nvim', PATH='/usr/bin:/bin',
                       XDG_CACHE_HOME=host_env['XDG_CACHE_HOME'], HC_TERMINAL_ID='test-pane',
                       HC_TERMINAL_SOCKET=host_env['HC_TERMINAL_SOCKET'])
        subprocess.run([nvim, '--server', socket, '--remote-expr',
                        "luaeval(\"require('sidekick.cli.session.herdr_app').publish_editor_host({hc_terminal='test-pane'})\")"],
                       check=True, capture_output=True, timeout=10)
        target.write_text('before herdr-app')
        subprocess.run([proxy, str(target)], env=app_env, check=True, timeout=10)
        assert target.read_text() == 'edited\n'
        print('herdr-app: proxy finds the host Neovim through the core terminal endpoint')

        # agents-bridge: bridge.json's `editor` value (`<path> editor`, the path quoted when it has spaces) is run
        # through sh with the file after it, and the proxy itself (KOALA_EDITOR_NO_BRIDGE=1) is the fallback editor.
        fake_dir = root / 'dir with space'
        fake_dir.mkdir()
        fake = fake_dir / 'agents-bridge'
        fake.write_text('#!/bin/sh\nprintf "%s\\n" "$AGENTS_BRIDGE_FALLBACK_EDITOR" > "$FAKE_OUT"\nprintf "%s\\n" "$@" >> "$FAKE_OUT"\n')
        fake.chmod(0o755)
        info = run_dir / 'bridge.json'
        def bridge_json(editor):
            info.write_text(json.dumps({'pid': 1, 'port': 1, 'version': '1', 'protocol': {'major': 1, 'minor': 0},
                                        'token': 'x', 'editor': editor}))
        out = root / 'fake.out'
        bridged = dict(env, FAKE_OUT=str(out))
        for label, editor in (('quoted path with spaces', f'"{fake}" editor'), ('plain path', None)):
            if editor is None:
                plain = root / 'agents-bridge'
                plain.write_text(fake.read_text())
                plain.chmod(0o755)
                editor = f'{plain} editor'
            bridge_json(editor)
            target.write_text('untouched')
            subprocess.run([proxy, '+7', str(target)], env=bridged, check=True, timeout=10)
            lines = out.read_text().splitlines()
            # `editor` is the program's own first argument; whatever the agent passes follows
            assert lines == [f'KOALA_EDITOR_NO_BRIDGE=1 {shlex.quote(proxy)}', 'editor', '+7', str(target)], (label, lines)
            assert target.read_text() == 'untouched', 'the bridge path must not use the Neovim path'
            out.unlink()
        # what `agents-bridge editor` runs when nobody can take the file: the proxy again, on the Neovim path
        subprocess.run(['sh', '-c', f'KOALA_EDITOR_NO_BRIDGE=1 {shlex.quote(proxy)} "$@"', 'sh', str(target)], env=env,
                       check=True, timeout=10)
        assert target.read_text() == 'edited\n', target.read_text()
        # opt-out, a missing bridge bin, no editor field, no bridge.json: exactly the old behaviour
        for label, extra, setup in (('opt-out', {'KOALA_EDITOR_NO_BRIDGE': '1'}, lambda: None),
                                    ('missing bin', {}, lambda: bridge_json('/nowhere/agents-bridge editor')),
                                    ('no editor field', {}, lambda: info.write_text(json.dumps({'pid': 1}))),
                                    ('no bridge.json', {}, lambda: info.unlink())):
            bridge_json(f'"{fake}" editor')
            setup()
            target.write_text('before ' + label)
            subprocess.run([proxy, str(target)], env=dict(bridged, **extra), check=True, timeout=10)
            assert target.read_text() == 'edited\n', (label, target.read_text())
            assert not out.exists(), label
        print('Bridge: the proxy runs the bridge.json editor with itself as the fallback; opt-out, missing bin and no bridge.json keep the Neovim path')

        # The real agents-bridge, with no Neovim subscribed for the agent: `agents-bridge editor` falls back to
        # the proxy on the Neovim path; and the same through a state dir that is not the proxy's default.
        real = shutil.which('agents-bridge', path=os.environ['PATH'])
        assert real, 'agents-bridge is not on PATH'
        state = root / 'bridge-state'
        real_env = dict(env, AGENTS_BRIDGE_DIR=str(state), PATH=f'{pathlib.Path(real).parent}:/usr/bin:/bin')
        subprocess.run([real, 'serve', '--detach'], env=real_env, check=True, timeout=15)
        try:
            assert json.loads((state / 'bridge.json').read_text())['editor'].endswith(' editor')
            target.write_text('before the real bridge')
            subprocess.run([proxy, str(target)], env=real_env, check=True, timeout=15)
            assert target.read_text() == 'edited\n', target.read_text()
            print('Real agents-bridge: no editor client for the agent, so the call lands on the Neovim path')
        finally:
            subprocess.run([real, 'stop'], env=real_env, timeout=15)
    finally:
        server.terminate()
        server.communicate(timeout=5)
