## 1. kv: the `--edit-prompt` command (koala-monorepo/kv)

- [x] 1.1 Add `--edit-prompt` to `cli.rs` with hidden `--fallback` and `--pane` stages, mutually exclusive with the other modes, and parse tests
- [x] 1.2 Bridge hand-off: read `bridge.json` (`AGENTS_BRIDGE_DIR`, else the per-OS state dir), and when its `editor` command is executable, exec it on the file with `AGENTS_BRIDGE_FALLBACK_EDITOR="<kv> --edit-prompt --fallback"`
- [x] 1.3 Read `editor_pane` from `bridge.json`, defaulting to `right`/`0.5`, with tests for present, absent, and no `bridge.json`
- [x] 1.4 Pane split: herdr-app `pane.split` (terminal, direction, size, env, focus) and herdr `pane split` (`--ratio 1-size`), running `kv --edit-prompt --pane <file>`; in place when neither host is present
- [x] 1.5 Fallback stage: create the ready and done FIFOs, split, wait for "ready" (5 s), re-run the bridge's `editor` on the file, and exit 0 on `opened`; otherwise wait on the done FIFO and exit with its result
- [x] 1.6 `--pane` stage: start Neovim with `KOALA_MODE=edit-prompt`, `KOALA_EDIT_PROMPT_AGENT`, the FIFOs and the file
- [x] 1.7 Tests with stub `herdr-app`, `herdr` and `agents-bridge` binaries on `PATH` covering: subscribed route, fallback with the ready handshake, handshake timeout, no bridge, outside a pane host

## 2. KoalaVim: light start

- [x] 2.1 Add the `edit-prompt` mode to `utils/modes.lua` (open `KOALA_ARGS`' file in the current window, markdown filetype, no dashboard)
- [x] 2.2 In `KoalaVim.spec`, when `KOALA_MODE=edit-prompt`, mark specs outside the eager list `lazy = true` and drop their `event`, keeping `keys`, `cmd` and `ft`; add the `ai.edit_prompt.eager` setting to `config_scheme.jsonc`
- [x] 2.3 Measure startup (`--startuptime`) in the mode and record it in the docs; trim the eager list if it is over 150 ms

## 3. KoalaVim: the prompt pane on the bridge

- [x] 3.1 `bridge.lua`: expose `editor_pane` from `bridge.json`
- [x] 3.2 `bridge_editor.lua`: single-agent mode when `KOALA_EDIT_PROMPT_AGENT` is set: subscribe for that agent, write "ready" to the ready FIFO once subscribed, put `editor.open` text in the current buffer, and reuse the draft-sync autocmds and the conflict diff split
- [x] 3.3 On close: `draft.put`, `agent.fill` when the text changed, quit once the fill is delivered or failed; on herdr register as the agent's client driver until then
- [x] 3.4 No-bridge path: on exit write the buffer to the file and signal the done FIFO
- [x] 3.5 Headless tests in `dev/` against a stub bridge: ready handshake, `editor.open` into the buffer, focus sync both ways, conflict diff split, fill on changed close, no fill on unchanged close

## 4. Docs and live check

- [x] 4.1 `docs/plugins/ai.md`: `EDITOR="kv --edit-prompt"`, the pane layout coming from agents-bridge's `config.json`, and the light mode
- [ ] 4.2 Live check in an isolated herdr-app: Claude with `EDITOR="kv --edit-prompt"`, Ctrl-G opens the pane at the configured side and size, composer sync both ways, the text returns on close
