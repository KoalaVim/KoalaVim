# AI

AI coding assistant integrations.

| Plugin | Description |
| --- | --- |
| [sidekick.nvim](https://github.com/folke/sidekick.nvim) | AI CLI sidecar (Claude, Copilot, Cursor, etc.) inside Neovim with NES inline next-edit suggestions and prompt send helpers. |

## EDITOR proxy

Sidecar-spawned CLIs receive `EDITOR` and `VISUAL` pointing at `bin/sidekick-editor-proxy-gedit`. The `-gedit` suffix makes Claude Code treat it as a GUI editor, so it keeps its screen visible instead of clearing it while the prompt is edited. This means the CLI's native edit-in-editor keybind (Ctrl+X for cursor/codex, Ctrl+X Ctrl+E for claude) opens the prompt in the running Neovim instance rather than spawning a nested editor. The file opens in a below-split; saving and closing the split returns the edited text to the CLI.

For Claude Code the round-trip does not keep `$EDITOR` open, so Claude keeps rendering and scrolling while you write the prompt:

1. **Open**: on Ctrl+G the proxy hands Claude's temp file (`claude-prompt-*.md`) to Neovim, which copies it into a scratch prompt buffer; the proxy exits at once and Claude resumes.
2. **Return**: when you close the prompt split with changes, Neovim sends Ctrl+G back to the pane the edit came from. On that second call the proxy writes the edited text into Claude's new temp file and exits, so Claude loads it as its input (not submitted). Closing without changes sends nothing.

If Claude does not pick up the return within 15 s (for example a dialog is in front; the first Ctrl-G after Claude starts can take ~11 s), you get a warning and the text is kept in a register. Other CLIs keep the blocking round-trip.

That Ctrl+G exchange is the **fallback**. With agents-bridge installed the same proxy uses the bridge (below), which runs the exchange itself and keeps one draft shared with other clients.

`<C-e>` remains the KoalaVim parse-and-inject prompt overlay and is unchanged by this feature.

## agents-bridge (shared draft)

agents-bridge is a small standalone program that holds one draft prompt per coding agent and shares it among clients: the agent's plugin, editors such as KoalaVim, and UIs such as the markdown viewer's page. KoalaVim takes part as an `editor` client (`lua/KoalaVim/utils/ai/bridge.lua`, `bridge_editor.lua`). The protocol is in agents-bridge's `SPEC.md`.

**Install.** In the agents-bridge repo run `make install` (the binary goes to `~/.local/bin`, which must be on `PATH`). Nothing else is configured: KoalaVim starts it for you.

**State dir and discovery.** The bridge keeps `bridge.json` (port, token, `editor`) in its state dir: `$AGENTS_BRIDGE_DIR` if set, else `~/Library/Application Support/agents-bridge` on macOS, `$XDG_STATE_HOME/agents-bridge` (default `~/.local/state/agents-bridge`) on Linux and `%LOCALAPPDATA%\agents-bridge` on Windows. KoalaVim connects over loopback TCP to the port in `bridge.json`, says `hello` with the token as role `editor`, and re-reads `bridge.json` on every reconnect (the port and token change when the bridge restarts). If no live bridge is found it runs `agents-bridge serve --detach` once per Neovim session, when the binary is on `PATH`. The connection is made only when Neovim runs in herdr or herdr-app, and is skipped with `KOALA_EDITOR_NO_BRIDGE=1`.

**`$EDITOR`.** `$EDITOR` and `$VISUAL` of sidekick's agents stay the proxy (`bin/sidekick-editor-proxy-gedit`), so sidekick needs no change. When `bridge.json` exists and its `editor` value (`<path to agents-bridge> editor`, the path quoted if it has spaces) names an executable, the proxy runs that value through `sh` with the agent's arguments, with `AGENTS_BRIDGE_FALLBACK_EDITOR` set to itself plus `KOALA_EDITOR_NO_BRIDGE=1`. With no `bridge.json`, with a binary that is gone, or with `KOALA_EDITOR_NO_BRIDGE=1` in the environment, the proxy does what is described above. To use the bridge's editor without the proxy, set `EDITOR` to the `editor` value from `bridge.json` (or `agents-bridge editor`).

**What happens on Ctrl+G.**

1. The agent runs `agents-bridge editor <file>`, which asks the bridge. The bridge puts the file's text in the draft and sends `editor.open` to the Neovim subscribed for that agent.
2. Neovim claims the agent and opens the prompt in the usual place: its own pane with `ai.mux.editor`, else a split. If this Neovim already has that agent's prompt open, it focuses it.
3. When you close it with changes, Neovim writes the draft and sends `agent.fill`. The bridge presses the editor key in the agent and hands the text to its next `$EDITOR` call, and the claim is released. Closing without changes sends nothing. If the agent does not pick the text up within 15 s (the bridge's round-trip timer, `AGENTS_BRIDGE_ROUND_TRIP_MS`), the text is kept in the unnamed register and you get a warning.

When the bridge is active the Claude-specific code in `general.open_editor_file` (`pending_return`, `write_editor_return`, the FIFO) is not used. It runs only on the fallback path: the proxy is called again with `KOALA_EDITOR_NO_BRIDGE=1` because no Neovim is subscribed for the agent, the agent is not in a herdr or herdr-app pane, the bridge is down, or there is no bridge.

**Client driver.** agents-bridge presses keys itself only in herdr-app terminals. For every other host it needs a client that registers as the *driver* (`driver.register`), and KoalaVim does that for the agents it runs, keeping the set current as sidekick starts, attaches and stops them (`SidekickCliAttach`, `SidekickCliDetach`, `TermOpen`, `TermClose`):

| Agent | Key | `driver.press` |
| --- | --- | --- |
| sidekick agent in a herdr pane | `herdr:<pane>@<socket>` | `herdr pane send-keys <pane> ctrl+g` (`editor`) or `enter` |
| agent in a `:terminal` of this Neovim | `nvim:<job>`, and this Neovim's own pane key (what the agent's environment names) | `chansend` of Ctrl-G or Enter |
| agent in a herdr-app terminal | `app:<terminal>` | the bridge's built-in driver |

An agent KoalaVim did not start has no driver, so the bridge has no editor path for it: its editor key still works, but a fill from another client fails with `no_driver`. A `:terminal` agent that is named by `nvim:<job>` needs `AGENTS_BRIDGE_AGENT=nvim:<job>` in its environment, because by default it is keyed by the herdr or herdr-app terminal Neovim itself runs in.

**Prompt buffer sync.** A prompt open in a split follows the shared draft: it is written (`draft.put`) on `FocusLost`, `BufLeave`, `WinLeave` and on `CursorHold` (at most every 2 s), and read (`draft.get`) on `FocusGained` and `BufEnter`. A newer draft replaces the buffer as one undo step, so a single `u` brings your text back. If both sides changed, the other side opens in a diff split (`do` takes hunks; close it to keep the buffer's text). A prompt edited in a pane of its own (`ai.mux.editor`) is a separate Neovim on a file and is synced when it closes.

**Log.** To trace a bridge stop/restart or a Ctrl-G round trip, KoalaVim writes `vim.fn.stdpath('log') .. '/koalavim-agents-bridge.log'` (`~/.local/state/nvim/koalavim-agents-bridge.log` by default; `$KOALA_BRIDGE_LOG` names another file; capped at 1 MiB, the old file becomes `.1`; code in `utils/ai/bridge_log.lua`). One line per step, with an ISO UTC timestamp to the millisecond, so it can be lined up with the bridge's `bridge.log`, the viewer's `<run dir>/daemon.log` and the Claude mod's debug log: `serve --detach` (and why), connect, `hello` (named `koalavim pid=<nvim pid>` in the bridge's log), drop and reconnect backoff, `driver.register`, `driver.press` (agent, key, how it was pressed, duration), `editor.open` (agent, text length, a refreshed stale pane), the close and its `agent.fill` result, and each failed request with its code. Never the token or the prompt text.

**Fallback.** Without agents-bridge nothing is lost: the proxy and `open_editor_file` behave exactly as in the EDITOR proxy section, and no draft is shared.

**Try it.** The dev tests run against a real `agents-bridge serve` in a temporary `AGENTS_BRIDGE_DIR` (they never touch your own bridge), with `agents-bridge` on `PATH`; run them from the repository root:

```sh
nvim --headless -u NONE -l dev/test-bridge.lua          # client: hello+token, draft.changed, driver.press, restart, auto-start
nvim --headless -u NONE -l dev/test-bridge-driver.lua   # client driver: herdr send-keys, chansend, the driven set
nvim --headless -u NONE -l dev/test-bridge-editor.lua   # editor.open, claim, draft sync, fill on close
nvim --headless -u NONE -l dev/test-bridge-editor-pane.lua   # a second editor.open refreshes the open pane editor
nvim --headless -u NONE -l dev/test-edit-prompt-pane.lua     # the light prompt pane (kv --edit-prompt) on a real bridge
nvim --headless -u NONE -l dev/test-edit-prompt-mode.lua     # edit-prompt mode, light plugin spec, bridge.json editor_pane
python3 dev/test-app-editor.py                          # herdr-app path (fake herdr-app)
python3 dev/test-mux-editor.py                          # herdr path (real isolated herdr)
python3 dev/test-editor-proxy.py                        # proxy: bridge hand-over, opt-out, fallback
```

To check it by hand: start KoalaVim (`kv`) in a herdr-app or herdr pane, start an agent from sidekick, and in the agent check `echo $EDITOR` (the proxy) and `agents-bridge status` / `jq .editor "$AGENTS_BRIDGE_DIR/bridge.json"`. Ctrl+G in the agent then opens the prompt in Neovim.

- **A bridge of its own.** The agent's `$EDITOR` call must find the same `bridge.json` as Neovim. In herdr-app, agents get the terminal core's environment, not Neovim's, so `AGENTS_BRIDGE_DIR=/tmp/ab kv` alone is not enough: set `AGENTS_BRIDGE_DIR` for the agent too, for example with a small wrapper script as sidekick's tool command (`#!/bin/sh` / `export AGENTS_BRIDGE_DIR=/tmp/ab` / `exec claude "$@"`).
- **The fallback.** The same kind of wrapper with `export KOALA_EDITOR_NO_BRIDGE=1` brings back the exchange described at the top.

## `kv --edit-prompt` (agents KoalaVim did not start)

An agent in its own herdr or herdr-app tab has no KoalaVim subscribed for it, so Ctrl-G there falls back to an editor inside the agent's terminal. Set the agent's editor to `kv --edit-prompt` and the prompt opens in a light KoalaVim pane beside the agent instead, with what Ctrl-E gives inside KoalaVim: the agent keeps running, the web composer stays in step, and the text goes back on close.

```sh
export EDITOR="kv --edit-prompt"   # or VISUAL; for Claude Code, in the shell that starts it
```

**Flow.**

1. With agents-bridge running, `kv --edit-prompt <file>` hands the call to `agents-bridge editor` (the `editor` value of `bridge.json`), with itself as the fallback editor. A KoalaVim already subscribed for the agent gets the prompt as with Ctrl-E, and no pane opens.
2. Otherwise (no subscriber) the fallback is `kv --edit-prompt --fallback`: it splits the agent's pane (`herdr-app do pane.split`, or `herdr pane split` then `herdr pane run`), starts a light KoalaVim there on a copy of the prompt (`KOALA_MODE=edit-prompt`) and exits at once, so the agent draws again within milliseconds, as the editor proxy did before the bridge. The light KoalaVim joins the bridge as an editor client for that one agent (and as its client driver on herdr, where the bridge has no built-in one), then runs the bridge's `editor` command itself for the agent (`KOALA_EDIT_PROMPT_ASK`): the bridge sends `editor.open` to the pane with the draft or the agent's text. If the bridge does not answer, the pane edits the copy as the prompt and still sends it on close. Without a bridge, `kv` waits for the pane to close and the agent reads the file.
3. In the pane the prompt is the file's buffer. It follows the bridge's draft like a prompt split does (`draft.put` when focus leaves and on `CursorHold`, `draft.get` when focus returns as one undo step, a diff split when both sides changed). Close it with `:q`, `:wq` or `ZZ`: a changed text goes out as `draft.put` then `agent.fill`, a status line shows while it is delivered, and the pane quits when the bridge reports the fill delivered. If the agent does not take it, the pane stays with the text (also in the unnamed register) so nothing is lost. An unchanged close sends nothing.
4. Without the bridge (no `bridge.json`, or `KOALA_EDITOR_NO_BRIDGE=1`) `kv` waits for the pane and the agent reads the file, as with any `$EDITOR`. Closing saves the buffer; `:cq` leaves without keeping it. Outside herdr and herdr-app the light KoalaVim runs in the agent's terminal.

**Pane layout.** Direction and size come from the `editor_pane` object that agents-bridge publishes in `bridge.json` (set in the bridge's `config.json`: `{"editor_pane": {"direction": "right" | "down", "size": 0.5}}`, `size` being the new pane's share). Without the bridge, or with an older one, the defaults `right` and `0.5` apply. `ai.mux.editor_size` is not used. `lua/KoalaVim/utils/ai/bridge.lua` exposes the same values as `editor_pane()`. herdr's own `--ratio` is the share of the pane being split, so `kv` passes `1 - size` there; herdr-app's `size` is the new pane's share.

**Light start.** `KOALA_MODE=edit-prompt` (set by `kv`, which also sets `KOALA_NO_SESSION`: no session is restored or saved) loads only the colorscheme, which-key, completion, autopairs, treesitter, markdown rendering, lualine (statusline only, no winbar), noice and dressing (`ai.edit_prompt.eager`, a list of lazy.nvim plugin names, read from the default, user and env `.kvim.conf`, not the repo's). Every other KoalaVim plugin stays installed but is `lazy` and loses its `event` triggers (`lua/KoalaVim/spec.lua`), so it loads through its keys, commands or filetypes, or when something requires it (for example `:NvimTreeOpen` loads the tree). Plugins with a `markdown` filetype trigger (checkmate, mermaid-viewer) load with the prompt. Specs in the env's own `plugins/` directory are not changed. The file is opened by the mode, not passed to Neovim as an argument, because some plugins load eagerly when Neovim has arguments.

**In the markdown viewer.** The vim mode of [claude-markdown-viewer](https://github.com/ofirgall/claude-markdown-viewer) runs Neovim behind the web composer and can use the same light start: set its `nvimCommand` to `KOALA_MODE=edit-prompt KOALA_NO_SESSION=1 kv`. The page draws the command line and messages, so noice is not loaded there (`vim.g.mdp_composer`).

Startup, measured with `nvim --startuptime` through `kv --edit-prompt --pane` (the web-page-editor env, macOS, Neovim 0.12.4, in a tmux pane): from the `nvim` process starting to the prompt drawn and the pane wired, 114 to 154 ms over 8 runs (median 126 ms); nvim itself starts in about 16 ms in that terminal and the first, empty screen is up after about 50 ms. The pane needs the loaded plugins listed above and nothing else: KoalaVim, lazy.nvim, ofirkai, treesitter, render-markdown, checkmate, mermaid-viewer, blink.compat and fidget. Over 150 ms, trim `ai.edit_prompt.eager`.

**Tests.** `dev/test-edit-prompt-pane.lua` (ready handshake, `editor.open` into the buffer, sync both ways, the diff split, fill and no fill on close, a fill the agent never takes, direct mode, no bridge) runs against a real `agents-bridge serve` in a temporary `AGENTS_BRIDGE_DIR` with a stub `herdr` as the agent; `dev/test-edit-prompt-mode.lua` covers the mode, the light spec and `editor_pane()`. The `kv` side is covered by `cargo test` in koala-monorepo/kv (`tests/edit_prompt.rs`, with stub `agents-bridge`, `herdr-app`, `herdr` and `nvim`).
