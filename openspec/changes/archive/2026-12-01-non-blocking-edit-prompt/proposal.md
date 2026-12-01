# Proposal

## Why

When Claude Code's prompt is edited in Neovim through the `$EDITOR` proxy, Claude blocks on the editor process for the entire edit. While blocked its fullscreen TUI stops rendering: streamed output freezes and the conversation cannot be scrolled, so the user writes the prompt blind to what Claude is doing. This is the main friction left in the Claude integration.

## What Changes

- The `$EDITOR` round-trip for Claude no longer holds the editor process open while the user edits. It is split into two short calls:
  - **Open**: on Ctrl-G the proxy hands the temp file's text to Neovim, which opens it in a scratch copy in the same prompt window as today; the proxy exits immediately and Claude resumes rendering.
  - **Return**: when the prompt window is closed with changes, Neovim re-triggers Claude's editor (Ctrl-G to the originating pane); on that second call the proxy writes the edited text into Claude's new temp file and exits immediately, so Claude loads it as its input.
- The proxy recognises a completion marker inside the `--remote-expr` output (which is wrapped in terminal escape sequences when run under Claude) and exits without waiting.
- A return that Claude never picks up (e.g. a dialog is in front) expires after a short timeout with a warning, so a stale prompt is never pushed by a later, unrelated Ctrl-G.
- No new features: keybinds, window layouts, prompt-buffer mappings, focus handling and the end result (edited text in Claude's input, not submitted) are unchanged. Other AI CLIs keep the current blocking round-trip.

## Capabilities

### New Capabilities

_None._

### Modified Capabilities

- `ai-integration`: the "Native CLI editor via EDITOR proxy" requirement changes from "the CLI blocks until the split closes" to "the CLI is released immediately and the edited text is returned by re-triggering the CLI's editor" for Claude.

## Impact

- `bin/sidekick-editor-proxy-gedit` and `bin/sidekick-editor-proxy-gedit.ps1`: exit on the completion marker.
- `lua/KoalaVim/utils/ai/general.lua`: `open_editor_file()` (open vs. return mode, scratch-buffer copy, pending return with timeout) and the close handler (re-trigger via the sidekick terminal channel or herdr `send-keys`).
- Depends on Claude Code behaviour verified in a spike on 2.1.333: Ctrl-G is accepted mid-turn, the input is replaced by the temp file's contents, and keys are buffered while `$EDITOR` runs.
