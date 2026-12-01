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

If Claude does not pick up the return within ~2 s (for example a dialog is in front), you get a warning and the text is kept in a register. Other CLIs keep the blocking round-trip.

`<C-e>` remains the KoalaVim parse-and-inject prompt overlay and is unchanged by this feature.
