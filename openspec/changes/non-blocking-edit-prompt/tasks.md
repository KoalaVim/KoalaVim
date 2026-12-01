# Tasks

## 1. Proxy exits on the done marker

- [x] 1.1 In `bin/sidekick-editor-proxy-gedit`, after the `--remote-expr` call, `exit 0` when `remote_out` contains `__KOALA_EDITOR_DONE__`, otherwise keep the FIFO wait; verify against a `-u NONE` headless Neovim whose stubbed `open_editor_file` returns the marker wrapped in escape sequences (proxy exits 0 at once) and returns `''` (proxy still waits on the FIFO)
- [x] 1.2 Mirror the check in `bin/sidekick-editor-proxy-gedit.ps1` (`-like '*__KOALA_EDITOR_DONE__*'`); verify by reading the diff against 1.1 for identical behaviour

## 2. Open phase in `open_editor_file`

- [x] 2.1 Add a Claude temp-file check (basename `^claude%-prompt%-`) in `lua/KoalaVim/utils/ai/general.lua`; non-matching files keep the current blocking path unchanged; verify a Codex/Cursor-style path still blocks until close in a headless test
- [x] 2.2 For Claude files: read the file into a `nofile` scratch buffer, snapshot its lines, record the return target (origin window's terminal channel, or herdr `caller_pane`) and the existing session data, open the window on the next tick with `open_prompt_win` + `setup_prompt_split`, and return the marker; verify in a headless KoalaVim with a live `claude` (own `NVIM`, `mux.split=false`) that after Ctrl-G the prompt window shows Claude's input and Claude's screen no longer shows "Save and close the editor to continue…"

## 3. Return phase on close

- [x] 3.1 Add the single pending-return slot: `open_editor_file` writes pending lines with `writefile(lines, file, 'b')`, clears the slot, returns the marker; write errors notify at WARN and still return the marker; verify with a headless test that a pending return is written verbatim (multi-line, no trailing newline) and the slot is empty afterwards
- [x] 3.2 On `BufWinLeave`: if the lines differ from the snapshot, set the pending return and send Ctrl-G to the target (`nvim_chan_send(chan, '\x07')`, or herdr `send-keys` with the Ctrl-G key name confirmed from herdr); restore focus as today; verify in the live-Claude headless test that edited text lands in Claude's input unsubmitted, an unmodified close sends no Ctrl-G, and an emptied buffer clears the input
- [x] 3.3 Expire the pending return after ~2 s: clear the slot, warn, and put the text in a register; serialize closes so a second return waits for the first to finish or expire; verify by closing while a permission dialog blocks Ctrl-G (warning shown, register holds the text, a later manual Ctrl-G opens normally)
- [x] 3.4 Verify mid-turn behaviour in the live-Claude headless test: start a long reply, open/edit/close the prompt while it streams; the turn keeps streaming and the input holds the edited text

## 4. Docs and spec alignment

- [x] 4.1 Update `docs/plugins/ai.md` (the `$EDITOR` proxy paragraph) to describe the open/return flow for Claude and that Claude keeps rendering; verify the paragraph matches the implemented behaviour
- [x] 4.2 Run `openspec validate non-blocking-edit-prompt --strict` and verify it passes

## 5. Integration check

- [ ] 5.1 Manual check in the real KoalaVim with `cswap` and herdr `mux.split=true`: Ctrl-G in the Claude pane opens the prompt, scrolling Claude works while it is open, closing returns the edited text to the same pane, and a non-Claude CLI still uses the blocking round-trip
