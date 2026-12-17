# Proposal

## Why

Ctrl-G in an agent that KoalaVim did not start (a Claude in its own herdr or herdr-app tab, for example)
has no Neovim subscribed for it on agents-bridge, so the edit falls back to an editor inside the agent's
own terminal, or fails when none is set. The person wants the same experience Ctrl-E gives inside
KoalaVim: the prompt opens in a KoalaVim pane beside the agent, the agent keeps running, the web composer
stays in step, and the text goes back on close. A full KoalaVim is too slow to start for each prompt, so
this needs a light start.

## What Changes

- `kv --edit-prompt <file>` is a new launcher mode, meant as an agent's `$EDITOR` / `$VISUAL`.
- When agents-bridge is running, it hands the call to `agents-bridge editor`. A KoalaVim subscribed for
  the agent gets the prompt as today (the Ctrl-E route).
- When no KoalaVim is subscribed, or the bridge is not running, and the agent runs in a herdr or herdr-app
  pane, it splits the agent's pane and starts a light KoalaVim there on the prompt. The split's direction
  and size come from the bridge's published `editor_pane` settings (agents-bridge `editor-pane-config`),
  not from `ai.mux.editor_size`. Outside a pane host it runs the light KoalaVim in place.
- With the bridge running, the light KoalaVim joins it as an editor client for that one agent and takes
  the edit the way a subscribed KoalaVim does: the agent is released at once, and on close the text goes
  back through `agent.fill`. Without the bridge, `kv` waits for the pane to close and the agent reads the
  file, as a plain `$EDITOR`.
- While the light pane is open, the prompt stays in step with the web composer, like the `bridge_editor`
  split: `draft.put` when focus leaves and on `CursorHold`, `draft.get` when focus returns, and a diff
  split when both sides changed.
- Light start (`KOALA_MODE=edit-prompt`) loads only what prompt editing needs: the theme, keymaps,
  markdown editing and completion. Every other plugin stays installed and loads on demand through its
  usual keys, commands or filetypes. No session is restored or saved.

## Capabilities

### New Capabilities
<!-- None -->

### Modified Capabilities
- `ai-integration`: adds the `kv --edit-prompt` editor, its pane placement from the bridge, the light
  prompt-editing start, and draft sync in the prompt pane. The existing EDITOR proxy requirement is
  unchanged.

## Impact

- kv CLI (`~/workspace/personal/koala-monorepo/kv`): `--edit-prompt` flag, the `edit-prompt` mode, the
  bridge hand-off, the pane split through `herdr-app do pane.split` or `herdr pane split`, and the wait.
- KoalaVim: `lua/KoalaVim/utils/modes.lua` (the `edit-prompt` mode), the plugin spec loading for the
  light start, `lua/KoalaVim/utils/ai/bridge_editor.lua` (an in-place prompt buffer for one agent, reusing
  its draft sync), `lua/KoalaVim/utils/ai/bridge.lua` (reading `editor_pane` from `bridge.json`).
- `docs/plugins/ai.md`: setting `EDITOR="kv --edit-prompt"`.
- Depends on agents-bridge's `editor-pane-config` for `editor_pane`; without it the defaults (`right`,
  `0.5`) apply.
