# rg-lua

A Neovim plugin for searching and replacing across files with ripgrep, featuring grouped search results and an interactive Search & Replace panel.

https://github.com/user-attachments/assets/09c99d28-3cfe-48dc-96c3-9bf5bd6bf17e

## Features

- Unified interactive side/main panel with dedicated **Search**, **Files**, and **Search & Replace** modes (`:RgSearch`, `:RgFiles`, `:RgReplace`)
- Switch seamlessly between Search, Files, and Replace modes without losing your query, filters, or target (`<leader>\m` / `<leader>\r`)
- Flexible query modes: Regex, Fixed Strings (`-F`), multi-term **OR**, multi-term **AND** (line-level in Search mode, file-level in Files mode), and **Unique** (`-m 1`) filtering
- Live inline `-` / `+` diff previews with regex capture group support (`$1`, `${name}`)
- Smart target switching (whole repo, current file, or multi-selected files/open buffers)
- Automatic filetype filter prefill based on the current file's extension
- Jump directly to matches (`<CR>`), mark & batch-open files (`m` / `O`), pick matching files in `fzf-lua` (`p` / `<leader>\p`), or save results to `.txt` (`s` / `<leader>\w`)

## Requirements

- Neovim 0.10+
- [ripgrep](https://github.com/BurntSushi/ripgrep) (`rg` in `PATH`)
- [fzf-lua](https://github.com/ibhagwan/fzf-lua) (optional, for pickers, mode selection, and confirmation prompts)
- [bat](https://github.com/sharkdp/bat) (optional, for syntax-highlighted file previews)
- [which-key.nvim](https://github.com/folke/which-key.nvim) (optional, auto-registers the `<leader>\` group in the replace panel)

## Installation

### Using lazy.nvim

```lua
{
  "stuckinsnow/rg-lua",
  dependencies = {
    "ibhagwan/fzf-lua", -- optional
  },
  config = function()
    require("rg-lua").setup()
  end,
}
```

## Configuration

```lua
require("rg-lua").setup({
  width_percent = 0.5,      -- Width of the side buffer (fraction of editor columns)
  use_main_buffer = false,  -- Open in the current window instead of a side split
  prefill_filetype = true,  -- Prefill Filetype / Files Filter in repo scope with current file's extension (e.g. *.lua)
})
```

## Commands

| Command                    | Description                                                                        |
| -------------------------- | ---------------------------------------------------------------------------------- |
| `:RgSearch [pattern]`      | Open unified panel directly in **Search** mode (supports visual selection)         |
| `:RgSearch! [pattern]`     | Same as `:RgSearch`, prefilling current filetype filter                            |
| `:RgSearchFile [pattern]`  | Open unified panel in **Search** mode scoped to the current file                   |
| `:RgFiles [terms]`         | Open unified panel directly in **Files** mode (file-level AND/OR multi-term find)  |
| `:RgFiles! [terms]`        | Same as `:RgFiles`, prefilling current filetype filter                             |
| `:RgReplace [pattern]`     | Open unified panel directly in **Search & Replace** mode (supports selection)      |
| `:RgReplace! [pattern]`    | Same as `:RgReplace`, forcing filetype filter prefill even if disabled in config   |
| `:RgReplaceFile [pattern]` | Open unified panel in **Search & Replace** mode scoped to the current file         |

> Visual mode: running `:'<,'>RgSearch`, `:'<,'>RgReplace`, or `:'<,'>RgReplaceFile` on a single-line selection prefills `Search` with the selected text and enables fixed-string (`-F`) mode.

## Lua API

```lua
local rg = require("rg-lua")

-- Open panel directly in Search mode
rg.search()
rg.search({ search = "foo bar", query_mode = "and", unique = false })

-- Open Search mode scoped to the current file
rg.search_file()

-- Open panel directly in Files mode (defaults to file-level AND)
rg.files()
rg.files({ search = "foo bar", query_mode = "or" })

-- Open panel directly in Search & Replace mode (whole repo)
rg.replace()

-- Open Search & Replace with options
rg.replace({
  search = "foo",
  replace = "bar",
  query_mode = "pattern", -- "pattern" | "or" | "and"
  unique = false,
  files_filter = "*.lua !*test*", -- or filetype = "lua"
  paths = "lua/",
  flags = "-w",
  fixed_strings = false,
  case_mode = "smart", -- "smart" | "ignore" | "sensitive"
  hidden = false,
  prefill_filetype = true,
  start_insert = true,
})

-- Open Search & Replace scoped to the current file
rg.replace_file()

-- Close active panel (rg.close_replace() is kept as an alias)
rg.close()
```

---

## Interactive Panel (`:RgSearch` / `:RgFiles` / `:RgReplace`)

All three commands open a **two-pane stacked panel** — a fixed-height pinned form at the top (`Search`, optional `Replace`, filters, `Target`) above a separately scrollable results pane with a pinned status `winbar` — so your inputs and match count stay visible while scrolling through long result lists:

- **Search mode (`:RgSearch`)**: Shows `Search`, `Filetype / Files Filter`, `Paths`, `Flags`, and `Target` (no `Replace` clutter) above grouped match lines. Supports Regex, Fixed (`-F`), multi-term **OR**, multi-term line-level **AND** (with per-term highlighting), and **Unique** (`-m 1`) mode.
- **Files mode (`:RgFiles`)**: Compact matching-file list with match counts. Defaults to **file-level AND** (finds files containing _all_ space-separated terms anywhere in the file), with one-key toggle to **OR** or **Pattern** (`<leader>\a`). Mark files with `m` and press `O` to open them into buffers, or press `p` for an `fzf-lua` multi-select preview picker.
- **Replace mode (`:RgReplace` / `:RgReplaceFile`)**: Adds the `Replace` field and live `-` / `+` inline diff preview when `Replace` is non-empty. Every replacement asks for confirmation, operates on live buffers (preserving Neovim undo history), and writes unopened files while preserving line endings.
- **Seamless split navigation**: `j` from the bottom of the form crosses into results, `k` from line 1 of results crosses back into the form, `i` from anywhere in results jumps straight into editing `Search`, and closing either split automatically closes both.
- **Triggering search**: Type in Insert mode and press `<Esc>` to search immediately; Normal-mode edits automatically re-search after a short debounce.
- **Filetype / Files Filter syntax**: Accepts space- or comma-separated ripgrep file types (`lua`, `!json`, `type:ts`, `!type:md`), extension shorthands (`.tsx`, `!.test.ts`), and globs (`*.lua`, `!*test*`).

### Key Bindings in Panel

#### Navigation & Results

| Mode | Key                 | Action                                                                                               |
| ---- | ------------------- | ---------------------------------------------------------------------------------------------------- |
| n, i | `<Tab>` / `<S-Tab>` | Cycle input fields / `Target` in form, or jump from results back to `Search` / `Target`              |
| i    | `<CR>`              | Move to next input field (or exit Insert mode on the last field)                                     |
| n    | `j` / `k`           | Seamlessly cross between the bottom of the form and the top of the scrollable results pane           |
| n    | `i`                 | From results pane: jump straight into Insert mode on the `Search` field                              |
| n    | `<CR>`              | Match/file: jump to exact line; non-match results line: fzf picker; `Target`: change target; input: search / focus results / replace |
| n    | `m`                 | In Files mode results: toggle mark on file under cursor                                         |
| n    | `O`                 | In Files mode results: open marked files (or all matching files) into buffers                   |
| n    | `p`                 | In results area: open matching files in `fzf-lua` multi-select picker                           |
| n    | `s`                 | In results area: save all results to a `.txt` file                                              |
| n    | `r`                 | In Replace mode results: replace just the match line or file under cursor                       |
| n    | `R`                 | In Replace mode results: replace all matches                                                    |
| n    | `q`                 | In results area: close panel (normal `q` still works on input lines)                            |
| n    | `<leader>q`         | Close panel from anywhere in the buffer                                                         |

#### Panel Actions (`<leader>\`)

| Key          | Action                                                                          |
| ------------ | ------------------------------------------------------------------------------- |
| `<leader>\m` | Cycle panel mode (`Search` → `Files` → `Replace`)                               |
| `<leader>\a` | Cycle query mode (`Pattern` → `OR` → `AND`)                                     |
| `<leader>\u` | Toggle unique files only (`-m 1`, first match per file)                         |
| `<leader>\p` | Open matching files in `fzf-lua` picker (multi-select with preview)             |
| `<leader>\w` | Save results to a `.txt` file                                                   |
| `<leader>\r` | Replace all matches (or switch directly to Replace mode from Search/Files)      |
| `<leader>\l` | Contextual replace (choose this line / this file / all matches on a match line) |
| `<leader>\s` | Toggle scope between `file` and `repo`                                          |
| `<leader>\t` | Change target (`Current File`, `Whole Repo`, `Pick File...`, `Open Buffers...`) |
| `<leader>\c` | Cycle case mode (`Smart Case` → `Ignore Case` → `Case Sensitive`)               |
| `<leader>\f` | Toggle Fixed Strings (`-F`) vs Regex                                            |
| `<leader>\h` | Toggle Hidden Files (`--hidden`, excluding `.git`)                              |
| `<leader>\q` | Close panel                                                                     |

---

## Syntax Highlighting

All panel highlight groups link to standard Neovim groups by default (`default = true`) and can be customized in your colorscheme:

- **Header & form**: `RgReplaceTitle`, `RgReplaceBadgeRepo`, `RgReplaceBadgeFile`, `RgReplaceBadgeActive`, `RgReplaceBadgeDim`, `RgReplaceHint`, `RgReplaceLabel`, `RgReplaceLabelIcon`, `RgReplacePlaceholder`, `RgReplaceSeparator`
- **Status**: `RgReplaceStatus`, `RgReplaceStatusOk`, `RgReplaceStatusWarn`, `RgReplaceStatusError`
- **Results & diff**: `RgReplaceFileIcon`, `RgReplaceFilePath`, `RgReplaceFileCount`, `RgReplaceMark`, `RgReplaceLineNr`, `RgReplaceGutter`, `RgReplaceMatch`, `RgReplaceDiffDelete`, `RgReplaceDiffAdd`, `RgReplaceDiffSignDelete`, `RgReplaceDiffSignAdd`, `RgReplaceMatchDelete`, `RgReplaceMatchAdd`

## Testing

Run the test suite in headless Neovim:

```bash
nvim --headless -u NONE --cmd "let mapleader = ' '" --cmd "set rtp+=." -l tests/run.lua
```
