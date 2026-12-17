## Context

KoalaVim already edits agent prompts in three ways, all from a Neovim that is already running:
- the EDITOR proxy (`bin/sidekick-editor-proxy-gedit`), for agents started by sidekick;
- `bridge_editor.lua`, which subscribes on agents-bridge for the agents it hosts, opens the prompt in a split or an `ai.mux.editor` pane, keeps the draft in step with the web composer, and returns the text with `agent.fill`;
- `app_editor.lua` and `mux_editor.lua`, which split herdr-app and herdr panes using `ai.mux.editor_size`.

None of them covers an agent no KoalaVim hosts. agents-bridge then answers `fallback` (SPEC 10.4), and the fallback editor runs inside the agent's terminal (SPEC 10.5). `kv` already starts KoalaVim in modes (`KOALA_MODE`, loaded by `utils/modes.lua`) and sets `KOALA_NO_SESSION` for them. agents-bridge's `editor-pane-config` change publishes `editor_pane` (direction and size) in `bridge.json`.

## Goals / Non-Goals

**Goals:**
- One `$EDITOR` value, `kv --edit-prompt`, that works in every agent: it reuses a subscribed KoalaVim, else opens a light KoalaVim pane beside the agent.
- The pane behaves like Ctrl-E: the agent keeps running, the composer stays in step, the text returns on close.
- The pane's layout follows the bridge's settings.
- A light start fast enough to open per prompt.

**Non-Goals:**
- Changing the sidekick EDITOR proxy or the existing `bridge_editor` split and `ai.mux.editor` paths.
- Reusing one light KoalaVim across prompts (a server that stays up). Each prompt gets its own pane.
- Terminals other than herdr and herdr-app for the pane; elsewhere it runs in place.

## Decisions

### 1. Flow

```
agent Ctrl-G
  -> kv --edit-prompt <file>
       bridge.json usable? --no--> pane (or in place) and WAIT for close  [plain $EDITOR]
       |yes
       exec agents-bridge editor <file>
            with AGENTS_BRIDGE_FALLBACK_EDITOR = "kv --edit-prompt --fallback"
         subscribed KoalaVim -> editor.open there, `opened`, exit 0      [Ctrl-E route]
         none -> runs the fallback:
           kv --edit-prompt --fallback <file>
             split the agent's pane (editor_pane), start light KoalaVim with
               KOALA_EDIT_PROMPT_AGENT=<agent key>, KOALA_EDIT_PROMPT_READY=<fifo>
             light KoalaVim: hello, register editor, subscribe for that agent,
               then writes "ready" to the fifo
             kv re-runs `agents-bridge editor <file>` -> editor.open to the pane,
               `opened`, exit 0: the agent is released, as with Ctrl-E
```

The hand-off through `agents-bridge editor` is the same trick the EDITOR proxy uses, so the precedence (a subscribed KoalaVim first) stays in one place: the bridge.

**Re-asking the bridge from inside the fallback** is what makes the pane behave like Ctrl-E rather than a blocking editor: the second call finds the pane subscribed, so the bridge does the draft-vs-file decision (SPEC 10.3.1), sends `editor.open`, and answers `opened`. If the ready handshake does not arrive within 5 s, or the second call answers anything but `opened`, `kv` falls back to waiting for the pane to close and the pane edits the file directly, so the prompt is never lost.

**Alternative rejected: the pane waits for close in every case.** Simpler, but the agent sits on its alternate screen (Claude clears it for terminal editors) for the whole edit, and the fill path and composer sync would not apply.

### 2. Pane split from `kv`, not from Neovim

`kv` is the process the agent runs, so it knows the agent's pane (`HC_TERMINAL_ID` / `HERDR_PANE_ID`). It reads `editor_pane` from `bridge.json` (defaults `right`, `0.5`) and runs:
- herdr-app: `herdr-app do pane.split {terminal, direction, size, env, focus: true}` with the command `kv --edit-prompt --pane <file>`;
- herdr: `herdr pane split <pane> --direction <d> --ratio <1 - size> --env ... --focus` (herdr's ratio is the first pane's share).
`ai.mux.editor_size` is not read on this path.

### 3. Light start

`kv --edit-prompt --pane <file>` starts Neovim with `KOALA_MODE=edit-prompt` and the file. In this mode `KoalaVim.spec` marks every plugin spec outside a short eager list (colorscheme, which-key, completion, autopairs, markdown rendering) `lazy = true` and drops its `event` triggers, keeping `keys`, `cmd` and `ft`, so a plugin still loads when the person uses it. `KOALA_NO_SESSION` is already set by `kv` for modes. The target is under 150 ms to the first screen; a task measures it.

### 4. The light KoalaVim as a bridge editor client

`bridge_editor.lua` gains a single-agent mode used when `KOALA_EDIT_PROMPT_AGENT` is set:
- it subscribes for that agent only, as an `editor` role, and claims it on `editor.open`;
- the prompt goes into the current window's buffer, not a split, reusing the existing draft-sync autocmds (`FocusLost`/`WinLeave` and `CursorHold` -> `draft.put`, `FocusGained` -> `draft.get`, the diff split on conflict);
- `:q` / `:wq` closes the edit: `draft.put`, `agent.fill` if the text changed, then `qa!` once the fill is delivered or failed (the bridge reports both);
- on herdr it registers as the agent's client driver (as it does for hosted panes) so the bridge can press Ctrl-G; on herdr-app the built-in driver does it.

### 5. Without the bridge

The pane edits `<file>` directly; on exit it signals `kv` through a FIFO (`KOALA_EDIT_PROMPT_DONE`), and `kv` exits 0. If the pane closes without writing (killed), `kv` exits 1 and the agent keeps its input.

## Risks / Trade-offs

- [Claude clears its screen for a terminal `$EDITOR` named `kv`] → with the bridge, the call returns in well under a second, so the flash is brief; without it, the agent's screen is replaced for the edit, as with any terminal editor. A `kv-edit-prompt-gedit` alias (the proxy's trick) can be added later if it matters.
- [Two Ctrl-G presses open two panes] → the bridge's claim is per agent; a second `kv --edit-prompt` finds the pane subscribed and the bridge routes to it.
- [Light start loads too little for someone's config] → the eager list is a KoalaVim setting (`ai.edit_prompt.eager`), and anything else still loads on its keys or commands.
- [`bridge.json` from an older bridge has no `editor_pane`] → defaults apply.

## Open Questions

- Should the pane take focus back to the agent after the fill? The draft says yes, matching Ctrl-E's `focus_after_edit`.
