---@meta
-- Generated from config_scheme.jsonc — do not edit manually.
-- Run: nvim -l scripts/gen_conf_types.lua

---@class KoalaVim.Conf
---@field ai KoalaVim.Conf.ai
---@field autocmds KoalaVim.Conf.autocmds
---@field autocomplete KoalaVim.Conf.autocomplete
---@field editor KoalaVim.Conf.editor
---@field lsp KoalaVim.Conf.lsp
---@field plugins KoalaVim.Conf.plugins
---@field ui KoalaVim.Conf.ui

---@class KoalaVim.Conf.ai
---@field auto_edit_prompt KoalaVim.Conf.ai.auto_edit_prompt
---@field cswap KoalaVim.Conf.ai.cswap
---@field default_tool string?
---@field edit_prompt_layout string
---@field edit_prompt_split string
---@field edit_prompt_vsplit_threshold number
---@field focus KoalaVim.Conf.ai.focus
---@field inline_float KoalaVim.Conf.ai.inline_float
---@field mux KoalaVim.Conf.ai.mux
---@field pi_prompt_anchor string?

---@class KoalaVim.Conf.ai.auto_edit_prompt
---@field count number
---@field enabled boolean
---@field render_delay_ms number
---@field window_ms number

---@class KoalaVim.Conf.ai.cswap
---@field account string?

---@class KoalaVim.Conf.ai.focus
---@field after_edit boolean
---@field on_send boolean

---@class KoalaVim.Conf.ai.inline_float
---@field leave_layout string
---@field line_numbers boolean
---@field min_height number
---@field min_width number

---@class KoalaVim.Conf.ai.mux
---@field editor boolean|string
---@field editor_size number? percent: of the agent pane (herdr-app splits) or the window (herdr floating)
---@field split boolean

---@class KoalaVim.Conf.autocmds
---@field absolute_lines boolean
---@field half_screen KoalaVim.Conf.autocmds.half_screen

---@class KoalaVim.Conf.autocmds.half_screen
---@field full_screen_width number?

---@class KoalaVim.Conf.autocomplete
---@field ghost_text boolean
---@field menu_height integer How many completions the menu shows at once; the rest are reached by scrolling
---@field kind_icons table<string, string> kind name -> icon, overriding blink.cmp's

---@class KoalaVim.Conf.editor
---@field indent KoalaVim.Conf.editor.indent

---@class KoalaVim.Conf.editor.indent
---@field tab_size KoalaVim.Conf.editor.indent.tab_size

---@class KoalaVim.Conf.editor.indent.tab_size
---@field max number
---@field min number

---@class KoalaVim.Conf.lsp
---@field autoformat KoalaVim.Conf.lsp.autoformat
---@field format KoalaVim.Conf.lsp.format
---@field tsgo KoalaVim.Conf.lsp.tsgo
---@field vtsls KoalaVim.Conf.lsp.vtsls

---@class KoalaVim.Conf.lsp.autoformat
---@field blacklist string[]
---@field blacklist_ft string[]

---@class KoalaVim.Conf.lsp.format
---@field blacklist string[]
---@field blacklist_ft string[]

---@class KoalaVim.Conf.lsp.tsgo
---@field enabled boolean

---@class KoalaVim.Conf.lsp.vtsls
---@field max_memory number?

---@class KoalaVim.Conf.plugins
---@field fff KoalaVim.Conf.plugins.fff
---@field open_jira KoalaVim.Conf.plugins.open_jira

---@class KoalaVim.Conf.plugins.fff
---@field additional_ignore_patterns string[]

---@class KoalaVim.Conf.plugins.open_jira
---@field jira_url string?

---@class KoalaVim.Conf.ui
---@field statusline KoalaVim.Conf.ui.statusline

---@class KoalaVim.Conf.ui.statusline
---@field icons_only boolean
