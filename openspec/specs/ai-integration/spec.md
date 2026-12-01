## Purpose

AI integration connects external AI CLI tools (Claude, Codex, Cursor) into the editor as a sidecar panel. It provides context sending, prompt editing in a full editor buffer, persistent prompt history, fast-typing detection, next-edit suggestions, and window management for the AI workflow.

## Requirements

### Requirement: AI CLI sidecar panel

The system SHALL integrate external AI command-line tools into a side panel within the editor. The panel SHALL support toggling visibility, showing/hiding, and selecting between multiple installed AI tools. Each tool session SHALL be independently manageable (attach, detach).

#### Scenario: Toggle AI panel
- **WHEN** the user presses the AI toggle key
- **THEN** the AI sidecar panel SHALL open (or close if already open)

#### Scenario: Select AI tool
- **WHEN** the user triggers tool selection
- **THEN** a picker SHALL show all available AI CLI tools, and selecting one SHALL switch the active tool

#### Scenario: Detach session
- **WHEN** the user detaches the current AI session
- **THEN** the session SHALL be disconnected from the panel, freeing it for a new session

### Requirement: Default AI tool management

The system SHALL support configuring a default AI tool via the config system or at runtime. When a default is set, AI operations SHALL use it without prompting. When no default is set, the user SHALL be prompted to select a tool.

#### Scenario: Default from config
- **WHEN** the config sets `ai.default_tool` to a tool name
- **THEN** that tool SHALL be used for all AI operations without prompting

#### Scenario: No default prompts selection
- **WHEN** no default AI tool is configured and the user triggers an AI operation
- **THEN** a tool selection picker SHALL appear

### Requirement: Context sending

The system SHALL allow sending context to the AI tool: the current file, a visual selection, or the current cursor context ("this"). Context SHALL be appropriately formatted for the AI tool's input format. Integration with the diff viewer SHALL provide additional context from diff sessions. Integration with the file explorer (nvim-tree) SHALL reference the explorer's file and directory nodes instead of the explorer buffer. When the prompt editor is open, context SHALL be inserted into the prompt editor; otherwise it SHALL be sent to the AI tool.

#### Scenario: Send file context
- **WHEN** the user triggers send-file-context
- **THEN** the current file's path and content SHALL be sent to the AI tool

#### Scenario: Send visual selection
- **WHEN** the user selects code in visual mode and triggers send-selection
- **THEN** the selected code with file path and line numbers SHALL be sent to the AI tool

#### Scenario: Send context from diff viewer
- **WHEN** the user triggers send-context while in a diff viewer panel
- **THEN** the context SHALL include the relevant file, its modification state, and any selected diff information

#### Scenario: Reference node under cursor from file explorer
- **WHEN** the user triggers send-context ("this" or "file") in the file explorer with no marked nodes and the cursor on a file or directory node
- **THEN** a reference to that node's path (cwd-relative, in the same `@path` format as file context) SHALL be sent

#### Scenario: Normal-mode send key in file explorer
- **WHEN** the user presses `<M-a>` in normal mode in the file explorer
- **THEN** the explorer node(s) SHALL be referenced as for send-context ("this") instead of toggling the AI panel
- **AND** `<M-a>` outside the file explorer SHALL keep toggling the AI panel

#### Scenario: Reference visually selected nodes from file explorer
- **WHEN** the user selects several lines in the file explorer in visual mode and triggers send-context
- **THEN** a reference for every file and directory node in the selection SHALL be sent, in tree order, separated by spaces

#### Scenario: Reference marked nodes from file explorer
- **WHEN** the user has marked nodes in the file explorer and triggers send-context in normal mode
- **THEN** a reference for every marked node SHALL be sent instead of the node under the cursor
- **AND** the explorer marks SHALL be cleared after sending

#### Scenario: Ignore non-path nodes in file explorer
- **WHEN** the user triggers send-context in the file explorer on a node without a path (e.g. the root header line)
- **THEN** nothing SHALL be sent and the user SHALL be notified that there is no node to reference

#### Scenario: Insert explorer references into prompt editor
- **WHEN** the prompt editor is open and the user triggers send-context in the file explorer
- **THEN** the references SHALL be inserted into the prompt editor at its cursor and focus SHALL move to the prompt editor
- **AND** nothing SHALL be sent directly to the AI tool

### Requirement: Prompt editing in editor buffer

The system SHALL support composing and editing AI prompts in a regular editor buffer instead of the terminal, providing full editing capabilities (vim motions, text objects, file picker, buffer picker). The buffer SHALL support submitting the prompt, recalling prompt history, and attaching file references.

#### Scenario: Open prompt editor
- **WHEN** the user presses the edit-prompt key while in the AI terminal
- **THEN** a split buffer SHALL open for composing the prompt with full editor capabilities

#### Scenario: Submit prompt
- **WHEN** the user finishes editing in the prompt buffer and submits
- **THEN** the prompt content SHALL be sent to the AI tool and the prompt buffer SHALL close

#### Scenario: Attach file reference
- **WHEN** the user presses the file-picker key inside the prompt buffer
- **THEN** a file picker SHALL open and the selected file's path SHALL be inserted into the prompt

### Requirement: Prompt history

The system SHALL maintain a persistent per-workspace, per-branch history of prompts sent to AI tools. The history SHALL be stored as structured records with timestamps, tool name, and branch information. A history picker SHALL support browsing at local (current branch), workspace (all branches), and global (all workspaces) scopes.

#### Scenario: Record prompt
- **WHEN** the user sends a prompt to the AI tool
- **THEN** the prompt SHALL be recorded with timestamp, tool name, cwd, and branch

#### Scenario: Browse local history
- **WHEN** the user opens prompt history in local scope
- **THEN** prompts from the current branch SHALL be shown in reverse chronological order

#### Scenario: Recall prompt from history
- **WHEN** the user selects a prompt from history
- **THEN** it SHALL open in the prompt editor buffer for editing and re-sending

#### Scenario: Switch scope
- **WHEN** the user presses the scope-toggle key while in the history picker
- **THEN** the picker SHALL switch between local, workspace, and global scopes

### Requirement: Prompt navigation

The system SHALL support navigating between prompts within the AI terminal buffer, jumping to the next/previous prompt marker.

#### Scenario: Jump to next prompt
- **WHEN** the user triggers next-prompt navigation in the AI terminal
- **THEN** the cursor SHALL jump to the next prompt marker in the terminal buffer

### Requirement: AI panel window management

The system SHALL support toggling the AI panel between half-screen and maximized width, and zooming the AI panel into a dedicated tab page. Window options specific to the AI terminal (terminal rendering settings) SHALL not leak into regular editor windows.

#### Scenario: Toggle max width
- **WHEN** the user toggles max/half size on the AI panel
- **THEN** the panel width SHALL switch between approximately half the screen and 95% of the screen

#### Scenario: Zoom to tab
- **WHEN** the user zooms the AI panel
- **THEN** the panel SHALL move to a new dedicated tab page, and zooming again SHALL return it

#### Scenario: Window option isolation
- **WHEN** a regular editor buffer is opened in a window that previously held the AI terminal
- **THEN** terminal-specific window options SHALL be cleaned up so the editor buffer renders normally

### Requirement: Fast-typing detection

The system SHALL detect when the user is typing quickly in the AI terminal (exceeding a configurable keystroke count within a time window) and automatically switch to the prompt editor buffer for a better editing experience. Keystrokes typed during the transition SHALL be captured and inserted into the prompt buffer.

#### Scenario: Fast typing triggers prompt editor
- **WHEN** the user types more than the configured number of printable characters within the configured time window in the AI terminal
- **THEN** the prompt editor buffer SHALL automatically open with the already-typed characters pre-filled

#### Scenario: Configurable thresholds
- **WHEN** the config sets `ai.auto_edit_prompt.count` to 5 and `ai.auto_edit_prompt.window_ms` to 800
- **THEN** fast-typing detection SHALL trigger after 5 keystrokes within 800ms

### Requirement: Next-edit suggestions (NES)

The system SHALL support inline AI-powered next-edit suggestions that can be toggled on and off. When enabled, the AI SHALL suggest the next likely edit based on context.

#### Scenario: Toggle NES
- **WHEN** the user toggles NES
- **THEN** inline next-edit suggestions SHALL be enabled (or disabled if already on)

### Requirement: File navigation from AI terminal

The system SHALL support navigating to files referenced in AI terminal output. The navigation SHALL support jumping to specific line numbers when the reference includes them (e.g., `file.lua:42`). Files SHALL open in the nearest editor window, not in the terminal pane.

#### Scenario: Go to file with line number
- **WHEN** the cursor is on a file reference `src/main.lua:42` in the AI terminal and the user triggers go-to-file
- **THEN** `src/main.lua` SHALL open in the nearest editor window with the cursor on line 42

#### Scenario: Go to file without line number
- **WHEN** the cursor is on a file path `src/main.lua` in the AI terminal and the user triggers go-to-file
- **THEN** `src/main.lua` SHALL open in the nearest editor window

### Requirement: Native CLI editor via EDITOR proxy

The system SHALL inject `EDITOR` (and `VISUAL`) for AI CLI processes spawned by the sidecar so that each CLI's native "edit in editor" action opens the given file in the already-running editor instance. The proxy SHALL NOT start a nested editor process. Closing the editing split SHALL unblock the CLI so it can read the file back as the new prompt.

For Claude Code, the `$EDITOR` process SHALL NOT stay open while the user edits: the proxy SHALL exit as soon as the prompt is in the editor, so Claude keeps rendering and scrolling, and the edited prompt SHALL be returned by re-triggering Claude's edit-in-editor action when the split is closed.

The existing KoalaVim edit-prompt overlay (parse terminal buffer, inject via key sequences) SHALL remain available and unchanged.

#### Scenario: CLI edit-in-editor opens the file in the running instance
- **WHEN** a sidecar-spawned AI CLI invokes `$EDITOR` on a temp file
- **THEN** that file's contents SHALL open in a split in the running editor instance and no new editor process SHALL be started as the editor

#### Scenario: Claude keeps rendering while the prompt is edited
- **WHEN** Claude invokes `$EDITOR` and the prompt is open in the editor split
- **THEN** the `$EDITOR` process SHALL have already exited, and Claude SHALL continue to render output and respond to scrolling while the split stays open

#### Scenario: Edited prompt returns to Claude on close
- **WHEN** the user changes the prompt in the split and closes it
- **THEN** Claude's edit-in-editor action SHALL be re-triggered in the pane the edit came from, and Claude's input SHALL be replaced with the edited text without being submitted

#### Scenario: Prompt returns while Claude is responding
- **WHEN** the user closes the edited split while Claude is in the middle of a turn
- **THEN** the edited text SHALL still replace Claude's input and the running turn SHALL NOT be interrupted

#### Scenario: Unmodified close leaves Claude's input untouched
- **WHEN** the user closes the split without changing the prompt
- **THEN** Claude's edit-in-editor action SHALL NOT be re-triggered and Claude's input SHALL keep its original text

#### Scenario: Emptied prompt clears Claude's input
- **WHEN** the user deletes all text in the split and closes it
- **THEN** Claude's input SHALL become empty

#### Scenario: Return that Claude does not pick up expires
- **WHEN** Claude does not invoke `$EDITOR` within a short timeout after the re-trigger (for example because a dialog is in front)
- **THEN** the user SHALL be warned, and the pending text SHALL NOT be delivered by any later edit-in-editor invocation

#### Scenario: Closing the split returns control to the CLI
- **WHEN** the user saves as needed and closes the split that holds a non-Claude CLI's temp file
- **THEN** the `$EDITOR` process SHALL exit successfully and the CLI SHALL be able to read the file contents as the prompt

#### Scenario: Unsaved edits are persisted before the CLI resumes
- **WHEN** the user modifies the buffer and closes the split without saving it explicitly
- **THEN** the edited text SHALL be what the CLI reads as its prompt

#### Scenario: Failed write is reported rather than hanging the CLI
- **WHEN** the edited text cannot be written back to the temp file
- **THEN** the user SHALL be notified at warning level and the `$EDITOR` process SHALL still exit so the CLI is not left waiting

#### Scenario: Editor stays responsive while the CLI waits
- **WHEN** the prompt is open in the split
- **THEN** the editor SHALL remain fully interactive, including windows and buffers unrelated to the prompt

#### Scenario: Focus returns to the AI terminal
- **WHEN** the split holding the prompt is closed
- **THEN** focus SHALL return to the AI terminal window (or multiplexer pane) the edit was started from, when it still exists

#### Scenario: Concurrent edit requests stay independent
- **WHEN** two AI CLI sessions each invoke `$EDITOR` on their own temp file
- **THEN** each SHALL open its own split, and closing one SHALL return its text only to the CLI it came from

#### Scenario: Unmodified close keeps the CLI's original temp contents
- **WHEN** the user closes the split of a non-Claude CLI's temp file without changing the buffer
- **THEN** the temp file SHALL still contain what the CLI wrote, and the `$EDITOR` process SHALL still exit so the CLI can proceed

#### Scenario: Paths with special characters
- **WHEN** the CLI passes a file path that contains spaces or other shell-special characters
- **THEN** the file SHALL still open in the running editor and the round-trip SHALL succeed

#### Scenario: RPC failure does not hang the CLI
- **WHEN** the proxy cannot reach the running editor (missing `NVIM` socket or RPC error)
- **THEN** the `$EDITOR` process SHALL exit with a non-zero status without waiting indefinitely

#### Scenario: Missing proxy does not block CLI startup
- **WHEN** the proxy script cannot be resolved on the runtime path
- **THEN** the AI CLI SHALL still start, and `EDITOR`/`VISUAL` SHALL NOT be overridden to a missing path

#### Scenario: Tool-specific editor configuration wins
- **WHEN** an AI CLI tool is configured with its own `EDITOR` or `VISUAL` value
- **THEN** that value SHALL be used for the spawned process instead of the proxy

#### Scenario: Temporary resources are cleaned up
- **WHEN** the `$EDITOR` process exits, whether the round-trip succeeded, failed, or was interrupted
- **THEN** the scratch resources it created for signalling SHALL be removed

#### Scenario: Native CLI keybind is the trigger
- **WHEN** the user presses the CLI's own edit-in-editor keybind inside the AI terminal
- **THEN** the `$EDITOR` proxy round-trip SHALL run, and the KoalaVim parse-and-inject overlay SHALL NOT be invoked as part of that keybind

#### Scenario: Existing edit-prompt overlay still works
- **WHEN** the user presses the KoalaVim edit-prompt key in the AI terminal
- **THEN** the existing parse-terminal-and-inject prompt buffer SHALL open as it does today
