## ADDED Requirements

### Requirement: Prompt editor command
`kv --edit-prompt <file>` SHALL edit an agent's prompt file when set as the agent's `$EDITOR` or `$VISUAL`. When agents-bridge is running, it SHALL hand the call to `agents-bridge editor`, so a KoalaVim already subscribed for the agent receives the prompt as with Ctrl-E. It SHALL open its own prompt pane only when the bridge answers that no editor client took the prompt, or when the bridge is not running.

#### Scenario: A KoalaVim is subscribed for the agent
- **WHEN** a KoalaVim hosting the agent is subscribed on the bridge and the agent runs `kv --edit-prompt <file>`
- **THEN** the prompt opens in that KoalaVim as with Ctrl-E
- **AND** no new pane is opened

#### Scenario: No KoalaVim is subscribed
- **WHEN** the bridge is running, no editor client is subscribed for the agent, and the agent runs `kv --edit-prompt <file>` in a herdr-app pane
- **THEN** a pane split off the agent's pane opens a light KoalaVim on the prompt

#### Scenario: The bridge is not running
- **WHEN** no bridge is running and the agent runs `kv --edit-prompt <file>` in a herdr or herdr-app pane
- **THEN** a pane split off the agent's pane opens a light KoalaVim on the file
- **AND** `kv` exits when that KoalaVim closes, with the edited text in the file

#### Scenario: Outside a pane host
- **WHEN** the agent runs `kv --edit-prompt <file>` outside herdr and herdr-app and no editor client takes the prompt
- **THEN** the light KoalaVim runs in the agent's terminal on the file and `kv` exits when it closes

### Requirement: Prompt pane placement from the bridge
The prompt pane's split direction and size SHALL come from the `editor_pane` object in agents-bridge's `bridge.json`. When the bridge is not running or `bridge.json` has no `editor_pane`, the defaults SHALL apply: direction `right`, size `0.5`. KoalaVim's `ai.mux.editor_size` SHALL NOT affect this pane.

#### Scenario: Bridge settings
- **WHEN** `bridge.json` holds `"editor_pane": {"direction": "down", "size": 0.35}` and the prompt pane opens
- **THEN** the pane is split below the agent's pane and takes 35% of it

#### Scenario: Settings unavailable
- **WHEN** the bridge is not running and the prompt pane opens
- **THEN** the pane is split to the right of the agent's pane and takes half of it

### Requirement: Prompt pane joins the bridge
When the bridge is running, the light KoalaVim in the prompt pane SHALL subscribe on the bridge as an editor client for that one agent and take the prompt through `editor.open`, so the agent is released at once. On close it SHALL send changed text with `agent.fill`, which sets the agent's input without submitting it, and the pane SHALL then close.

#### Scenario: Agent released while editing
- **WHEN** the prompt pane has the prompt and the person is editing
- **THEN** the agent's `$EDITOR` command has already exited and the agent keeps rendering

#### Scenario: Text returned on close
- **WHEN** the person changes the prompt in the pane and closes it
- **THEN** the agent's input holds the changed text, not submitted
- **AND** the pane closes

#### Scenario: Unchanged close
- **WHEN** the person closes the pane without changing the prompt
- **THEN** no fill is sent and the agent's input keeps its text

#### Scenario: Agent in a herdr pane
- **WHEN** the agent runs in a herdr pane, where the bridge has no built-in driver, and the person closes the changed prompt
- **THEN** the light KoalaVim acts as the agent's client driver until the fill is delivered or fails, and the agent's input holds the text

### Requirement: Draft sync in the prompt pane
While the prompt pane is open, the prompt SHALL stay in step with the bridge's draft that the web composer also edits, as the `bridge_editor` split does: the pane SHALL send `draft.put` when focus leaves it and on `CursorHold` (at most every 2 s), SHALL take `draft.get` when focus returns and replace the buffer in one undo step, and SHALL open the other side's text in a diff split when both sides changed.

#### Scenario: Web edit shown on focus
- **WHEN** the person edits the draft in the web composer and then focuses the prompt pane
- **THEN** the prompt buffer shows the composer's text, and one undo restores the previous text

#### Scenario: Pane edit shown on the page
- **WHEN** the person edits in the prompt pane and moves focus away from it
- **THEN** the web composer shows the pane's text

#### Scenario: Both sides changed
- **WHEN** the draft changed in the composer and the pane's buffer also changed since the last sync, and focus returns to the pane
- **THEN** a diff split shows the composer's text beside the buffer, and the buffer is not overwritten

### Requirement: Light prompt-editing start
`KOALA_MODE=edit-prompt` SHALL start KoalaVim with only what prompt editing needs loaded: the colorscheme, keymaps, markdown editing and completion. Every other plugin SHALL stay available and load on demand through its keys, commands or filetypes. It SHALL NOT restore or save a session.

#### Scenario: Fast start
- **WHEN** the prompt pane starts the light KoalaVim
- **THEN** LSP, the file tree, git and sidekick are not loaded at startup, and no session is restored

#### Scenario: Loading on demand
- **WHEN** the person uses a plugin's key or command in the light KoalaVim
- **THEN** that plugin loads and the key or command works
