# rg-lua

A Neovim plugin for searching and replacing across files with ripgrep, featuring grouped search results and an interactive Search & Replace panel.

https://github.com/user-attachments/assets/09c99d28-3cfe-48dc-96c3-9bf5bd6bf17e

## Features

- Interactive multi-term search with ripgrep (`:RgSearch`)
- AND/OR search modes and unique-file filtering
- Jump directly to matches from the results buffer (`<CR>`) or pick files with `fzf-lua`
- Interactive Search & Replace panel (`:RgReplace`, `:RgReplaceFile`) with live inline diff previews
- Supports regex capture groups (`$1`, `${name}`), fixed strings, case modes, file/type filters, custom paths, and arbitrary `rg` flags
- Smart target switching (whole repo, current file, or multi-selected files/open buffers)
- Automatic filetype filter prefill based on the current file's extension
- Fast async search with animated loading spinner
- Save search results to a `.txt` file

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

| Command                    | Description                                                                       |
| -------------------------- | --------------------------------------------------------------------------------- |
| `:RgSearch`                | Start interactive multi-term search                                               |
| `:RgFiles`                 | Prompt for terms (AND/OR) and pick matching files in `fzf-lua`                    |
| `:RgReplace [pattern]`     | Open interactive Search & Replace across the repo (supports visual selection)     |
| `:RgReplace! [pattern]`    | Same as `:RgReplace`, forcing filetype filter prefill even if disabled in config  |
| `:RgReplaceFile [pattern]` | Open interactive Search & Replace scoped to the current file (supports selection) |

> Visual mode: running `:'<,'>RgReplace` or `:'<,'>RgReplaceFile` on a single-line selection prefills `Search` with the selected text and enables fixed-string (`-F`) mode.

## Lua API

```lua
local rg = require("rg-lua")

-- Start interactive search
rg.search()

-- Open Search & Replace panel (whole repo)
rg.replace()

-- Open Search & Replace with options
rg.replace({
  search = "foo",
  replace = "bar",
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

-- Close active Search & Replace panel
rg.close_replace()
```

---

## Interactive Search (`:RgSearch`)

### Search Flow

1. Enter search terms (space-separated)
2. Choose search mode:
   - **Single term**: `All Results` vs `Unique Files Only`
   - **Multiple terms**: `OR Search`, `AND Search`, `Unique OR`, `Unique AND`
3. View grouped results with syntax highlighting

### Search Modes Explained

- **OR Search**: Find lines containing _any_ of the search terms
- **AND Search**: Find lines containing _all_ search terms on the same line
- **Unique**: Show only the first match per file (useful for file discovery)

### Key Bindings in Results Buffer

| Key    | Action                                                                                     |
| ------ | ------------------------------------------------------------------------------------------ |
| `<CR>` | On a match or file line: jump to that file and line; elsewhere: open `fzf-lua` file picker |
| `s`    | Save results to a `.txt` file                                                              |
| `q`    | Close results window (or return to previous buffer in `use_main_buffer` mode)              |

---

## Interactive Search & Replace (`:RgReplace` / `:RgReplaceFile`)

The Search & Replace panel opens a live editable form above a grouped match list (or `-` / `+` inline diff preview when `Replace` is non-empty).

- **Input fields (Repo scope)**: `Search`, `Replace`, `Filetype / Files Filter`, `Paths`, `Flags`
- **Input fields (File scope)**: `Search`, `Replace`, `Flags`
- **Target row**: Always displayed above the results divider (`Whole Repo`, selected paths, or the active file). Press `<CR>` on it to switch targets.
- **Triggering search**: Type in Insert mode and press `<Esc>` to search immediately; Normal-mode edits automatically re-search after a short debounce.
- **Filetype / Files Filter syntax**: Accepts space- or comma-separated ripgrep file types (`lua`, `!json`, `type:ts`, `!type:md`), extension shorthands (`.tsx`, `!.test.ts`), and globs (`*.lua`, `!*test*`).
- **Safe replacements**: Every replacement asks for confirmation. File scope operates on the live buffer (including unsaved edits) and preserves Neovim undo history. Repo scope updates loaded buffers in-place (auto-writing unmodified buffers) and writes unopened files on disk while preserving line endings.

### Key Bindings in Search & Replace Panel

#### Navigation & General

| Mode | Key                 | Action                                                                                |
| ---- | ------------------- | ------------------------------------------------------------------------------------- |
| n, i | `<Tab>` / `<S-Tab>` | Cycle forward/backward through input fields (includes the `Target` row in Normal)     |
| i    | `<CR>`              | Move to next input field (or exit Insert mode on the last field)                      |
| n    | `<CR>`              | On match/file: jump to location; on `Target`: change target; on input: search/replace |
| n    | `r`                 | In results area: replace just the match line or file under cursor                     |
| n    | `R`                 | In results area: replace all matches                                                  |
| n    | `q`                 | In results area: close panel (normal `q` still works on input lines)                  |
| n    | `<leader>q`         | Close panel from anywhere in the buffer                                               |

#### Panel Actions (`<leader>\`)

| Key          | Action                                                                          |
| ------------ | ------------------------------------------------------------------------------- |
| `<leader>\r` | Replace all matches                                                             |
| `<leader>\l` | Contextual replace (choose this line / this file / all matches on a match line) |
| `<leader>\s` | Toggle scope between `file` and `repo`                                          |
| `<leader>\t` | Change target (`Current File`, `Whole Repo`, `Pick File...`, `Open Buffers...`) |
| `<leader>\c` | Cycle case mode (`Smart Case` → `Ignore Case` → `Case Sensitive`)               |
| `<leader>\f` | Toggle Fixed Strings (`-F`) vs Regex                                            |
| `<leader>\h` | Toggle Hidden Files (`--hidden`, excluding `.git`)                              |
| `<leader>\q` | Close panel                                                                     |

---

## Syntax Highlighting

### Search Results Highlight Groups

```lua
"RgResultsHeader"
"RgResultsFile"
"RgResultsFileList"
"RgResultsLineNr"
"RgResultsMatch"
"RgResultsContent"
```

### Search & Replace Highlight Groups

All replace panel highlight groups link to standard Neovim groups by default (`default = true`) and can be customized in your colorscheme:

- **Header & form**: `RgReplaceTitle`, `RgReplaceBadgeRepo`, `RgReplaceBadgeFile`, `RgReplaceBadgeActive`, `RgReplaceBadgeDim`, `RgReplaceHint`, `RgReplaceLabel`, `RgReplaceLabelIcon`, `RgReplacePlaceholder`, `RgReplaceSeparator`
- **Status**: `RgReplaceStatus`, `RgReplaceStatusOk`, `RgReplaceStatusWarn`, `RgReplaceStatusError`
- **Results & diff**: `RgReplaceFileIcon`, `RgReplaceFilePath`, `RgReplaceFileCount`, `RgReplaceLineNr`, `RgReplaceGutter`, `RgReplaceMatch`, `RgReplaceDiffDelete`, `RgReplaceDiffAdd`, `RgReplaceDiffSignDelete`, `RgReplaceDiffSignAdd`, `RgReplaceMatchDelete`, `RgReplaceMatchAdd`

## Testing

Run the test suite in headless Neovim:

```bash
nvim --headless -u NONE --cmd "let mapleader = ' '" --cmd "set rtp+=." -l tests/run.lua
```
