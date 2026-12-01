# Design

## Context

Today Claude's Ctrl-G runs `bin/sidekick-editor-proxy-gedit <tmpfile>`. The proxy calls `open_editor_file(file, fifo, caller_pane)` in the host Neovim over `nvim --server "$NVIM" --remote-expr`, then blocks on a FIFO until the split is closed. Claude waits for `$EDITOR` to exit before it reads the file back. That wait also stops its rendering, which is the problem described in proposal.md.

Claude Code's editor exchange only goes one way: Claude writes the file, runs `$EDITOR`, waits for it to exit, and reads the file. It never watches the file afterwards. So the only way to hand text back after `$EDITOR` has exited is to make Claude run `$EDITOR` again, and only its Ctrl-G action does that.

A spike against Claude Code 2.1.333 (fullscreen TUI, vim editor mode) confirmed:
- Ctrl-G is accepted while Claude is mid-turn, and the turn keeps streaming.
- Claude's input is replaced with whatever the file holds when `$EDITOR` exits. An empty file clears the input.
- Keys that arrive while `$EDITOR` runs are buffered and processed afterwards.
- Run under Claude, `nvim --remote-expr` wraps its printed result in terminal escape sequences (`\E[?1049h … result … \E[?1049l`). The output therefore never equals the returned string exactly.
- Claude's temp files are named `claude-prompt-<uuid>.md`.

## Goals / Non-Goals

**Goals:**
- Claude never waits on `$EDITOR` for longer than one RPC call.
- The prompt window, its keymaps and focus handling look and behave as they do today.

**Non-Goals:**
- Changing the round-trip for other CLIs (Codex, Cursor, pi). They keep the blocking FIFO path.
- Submitting the prompt, new keybinds, or any change to the KoalaVim `<C-e>` overlay or fast-typing path.
- Removing the FIFO path. It stays as the fallback and the path for non-Claude CLIs.

## Decisions

### 1. Two-phase exchange: open, then return

`open_editor_file` behaves in one of two ways:

- **Return phase**, when a return is pending: write the pending lines into `file` with `writefile(lines, file, 'b')` (no trailing newline, so Claude's input doesn't gain an empty last line), clear the pending return, and send the done marker back.
- **Open phase**, otherwise, for a Claude temp file: read `file` into a scratch buffer and remember the original lines. Remember the return target (decision 4) and the existing session data (origin window and mode, herdr pane). On the next tick, open the window exactly as today (`open_prompt_win`, `setup_prompt_split`). Send the done marker back right away.
- **Non-Claude files** take the current blocking path unchanged.

On `BufWinLeave` of the scratch buffer:
- If the lines differ from the snapshot, set the pending return and re-trigger the target.
- In every case, restore focus as today.

*Alternatives considered:*
- **Paste the text into the terminal** (bracketed paste, then clear the input). Rejected: it depends on clearing first (Ctrl-C interrupts when the input is empty), long text collapses to `[Pasted text]`, and the result depends on vim mode.
- **Keep the editor process open but make Claude render anyway.** Not possible: Claude controls that wait.
- **Claude IDE/MCP protocol.** It cannot set the prompt text, only add `@file` mentions.

### 2. Detect Claude by its temp file name

The open phase applies when the file's basename matches `^claude%-prompt%-`. The proxy already receives this path, so neither the proxy's arguments nor sidekick need to change, and a herdr pane (where no sidekick terminal buffer exists to inspect) is covered too.

*Alternative:* resolve the agent from the origin window's `sidekick_cli`. Rejected: herdr and tmux panes have no such window, and the window that has focus when the call arrives isn't guaranteed to be the caller.

### 3. Scratch copy instead of editing the temp file

The open phase exits immediately, after which Claude reads the file and is free to delete it. So the buffer must not be backed by that file. A `nofile` scratch buffer holds the text, and the return phase writes into the new temp file of the second call.

### 4. Return target: the pane the edit came from

The target is stored when the file is opened:
- **herdr pane** (`caller_pane` set and different from Neovim's own pane): `herdr pane send-keys <pane> <ctrl-g>`.
- **Sidekick terminal in Neovim**: the terminal channel of the origin window, i.e. the focused `sidekick_terminal` buffer when the call arrives, which is the window where the user pressed Ctrl-G. Re-triggered with `nvim_chan_send(chan, '\x07')`. This also covers tmux sessions shown in a sidekick terminal, since the key is passed through.

### 5. One pending return at a time, with a timeout

There is only a single pending-return slot. If a second split closes while a return is pending, it waits until the first one is delivered or expires before re-triggering its own pane. With that rule, the next `$EDITOR` call is always the one the re-trigger caused, so concurrent sessions can't receive each other's text, and the proxy needs no session id.

The pending return expires after about 2 s (Claude normally calls back within tens of milliseconds). On expiry, the slot is cleared and the user gets a warning, with the text yanked to a register so it isn't lost. A later Ctrl-G the user presses then takes the normal open phase and can't pick up stale text.

*Alternative:* tag each session with an environment variable the proxy forwards. Rejected as more moving parts (sidekick and herdr env plumbing) for a race that needs two prompt windows closing within the same ~2 s.

### 6. Proxy exits on a contained marker

`open_editor_file` returns `__KOALA_EDITOR_DONE__` from both phases. The proxy exits 0 when `remote_out` **contains** the marker (`[[ $remote_out == *__KOALA_EDITOR_DONE__* ]]`; `-like '*…*'` in the `.ps1`). Anything else falls through to the existing FIFO wait, so the blocking path is unchanged.

The proxy runs the client as `nvim --headless --server … --remote-expr`. Without `--headless`, the client sees the terminal the CLI hands to `$EDITOR`, starts a TUI and waits ~1 s for answers to its terminal queries before sending the RPC (measured under Claude: ~1060 ms per proxy run vs. ~43 ms with `--headless`). It also stops the escape-sequence wrapping; the contained-marker match stays as a safety net. Write errors in the return phase are reported with `vim.notify` at warning level and still return the marker, so Claude is never left waiting.

## Risks / Trade-offs

- **Claude changes its temp-file naming or its Ctrl-G behaviour.** The open phase stops matching and the blocking path takes over, which is today's behaviour, so it fails safe. The naming check lives in a single function.
- **A dialog is in front of Claude when the split closes,** so Ctrl-G does nothing. The return expires with a warning, and the text is kept in a register.
- **Typing in Claude's own input while the split is open** is overwritten by the return. Today this can't happen because Claude is frozen. Accepted, because the split is where the prompt is being edited.
- **A return is pending and the user presses Ctrl-G themselves in another Claude within the ~2 s window.** That call would receive the pending text. This is extremely unlikely, and the timeout bounds the exposure.

## Migration Plan

This is a behaviour change only: no configuration or state to migrate. Rollback means reverting `open_editor_file` to its single blocking path. The proxies stay compatible either way, since they still wait on the FIFO whenever the marker is absent.

## Open Questions

- The exact herdr `send-keys` key name for Ctrl-G (`C-g` vs. `Ctrl+g`). Check against `herdr pane send-keys --help` during implementation. This doesn't affect the approach.
