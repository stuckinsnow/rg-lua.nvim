local M = {}

local parse = require("rg-lua.replace.parse")
local render_results = require("rg-lua.replace.render_results")

local NS_UI = vim.api.nvim_create_namespace("rg_lua_replace_ui")
local NS_RESULTS = vim.api.nvim_create_namespace("rg_lua_replace_results")

M.ROW_SEARCH = 4
M.ROW_REPLACE = 6

function M.setup_highlights()
	local links = {
		RgReplaceTitle = { link = "Title", default = true },
		RgReplaceBadgeRepo = { link = "DiagnosticInfo", default = true },
		RgReplaceBadgeFile = { link = "DiagnosticOk", default = true },
		RgReplaceBadgeActive = { link = "DiagnosticWarn", default = true },
		RgReplaceBadgeDim = { link = "Comment", default = true },
		RgReplaceHint = { link = "Comment", default = true },
		RgReplaceLabel = { link = "Identifier", default = true },
		RgReplaceLabelIcon = { link = "Special", default = true },
		RgReplacePlaceholder = { link = "NonText", default = true },
		RgReplaceSeparator = { link = "WinSeparator", default = true },
		RgReplaceStatus = { link = "DiagnosticInfo", default = true },
		RgReplaceStatusOk = { link = "DiagnosticOk", default = true },
		RgReplaceStatusWarn = { link = "DiagnosticWarn", default = true },
		RgReplaceStatusError = { link = "DiagnosticError", default = true },
		RgReplaceFileIcon = { link = "Special", default = true },
		RgReplaceFilePath = { link = "Directory", default = true },
		RgReplaceFileCount = { link = "Comment", default = true },
		RgReplaceMark = { link = "DiagnosticOk", default = true },
		RgReplaceLineNr = { link = "LineNr", default = true },
		RgReplaceGutter = { link = "WinSeparator", default = true },
		RgReplaceMatch = { link = "Search", default = true },
		RgReplaceDiffDelete = { link = "DiffDelete", default = true },
		RgReplaceDiffAdd = { link = "DiffAdd", default = true },
		RgReplaceDiffSignDelete = { link = "DiagnosticError", default = true },
		RgReplaceDiffSignAdd = { link = "DiagnosticOk", default = true },
		RgReplaceMatchDelete = { link = "CurSearch", default = true },
		RgReplaceMatchAdd = { link = "DiffText", default = true },
	}
	for group, def in pairs(links) do
		vim.api.nvim_set_hl(0, group, def)
	end
end

function M.get_win_width(win)
	if win and vim.api.nvim_win_is_valid(win) then
		return math.max(40, vim.api.nvim_win_get_width(win))
	end
	return 60
end

local function search_placeholder(state)
	if state.query_mode == "or" then
		return "space-separated terms — match ANY (Esc to search)..."
	elseif state.query_mode == "and" then
		if state.mode == "files" then
			return "space-separated terms — files with ALL terms (Esc to search)..."
		end
		return "space-separated terms — match ALL on line (Esc to search)..."
	end
	local info = parse.parse_flags_info(state.flags)
	if info.fixed_strings then
		return "literal text (Esc to search)..."
	end
	return "type search pattern (Esc to search)..."
end

function M.field_defs(state)
	local defs = {}
	local row = 4
	local function add(key, label, placeholder)
		table.insert(defs, {
			key = key,
			row = row,
			label = label,
			placeholder = placeholder,
		})
		row = row + 2
	end

	add("search", "Search", search_placeholder(state))

	if state.mode == nil or state.mode == "replace" then
		add("replace", "Replace", "replacement text (empty = search only)...")
	end

	if state.scope == "repo" then
		add("files_filter", "Filetype / Files Filter", "e.g. *.tsx, .lua, lua, !*test*...")
		add("paths", "Paths", "dirs or files e.g. lua/ src/app.lua (empty = whole repo)...")
		add("flags", "Flags", "rg flags e.g. -i (ignore case), -F (fixed), -w, --hidden...")
	else
		add("flags", "Flags", "rg flags e.g. -i (ignore case), -F (fixed), -w...")
	end

	return defs
end

function M.input_rows(state)
	local rows = {}
	for _, f in ipairs(M.field_defs(state)) do
		table.insert(rows, f.row)
	end
	return rows
end

function M.is_input_row(state, row)
	for _, f in ipairs(M.field_defs(state)) do
		if f.row == row then
			return true
		end
	end
	return false
end

-- 1-based row index of the Target selector line (last line of the pinned form window)
function M.target_row(state)
	local defs = M.field_defs(state)
	return defs[#defs].row + 1
end

-- 1-based row index of the first jumpable result line in results_buf (or nil if none)
function M.first_result_row(state)
	local best = nil
	for r, t in pairs(state.line_targets or {}) do
		if (t.kind == "file" or t.kind == "match") and (not best or r < best) then
			best = r
		end
	end
	return best
end

function M.sync_modifiable(state)
	if not vim.api.nvim_buf_is_valid(state.buf) or not vim.api.nvim_win_is_valid(state.win) then
		return
	end
	if vim.api.nvim_get_current_win() ~= state.win then
		return
	end
	local row = vim.api.nvim_win_get_cursor(state.win)[1]
	vim.bo[state.buf].modifiable = M.is_input_row(state, row)
end

--- Build the header + label + input lines and their highlight spans.
local function build_header_section(state, width)
	local lines = {}
	local hls = {} -- { row_0, col_start, col_end, hl_group }

	local function add_chunked_line(chunks)
		local row = #lines
		local parts = {}
		local col = 0
		for _, ch in ipairs(chunks) do
			local text, hl = ch[1], ch[2]
			table.insert(parts, text)
			if hl and #text > 0 then
				table.insert(hls, { row, col, col + #text, hl })
			end
			col = col + #text
		end
		table.insert(lines, table.concat(parts))
	end

	-- Line 1: Title + scope badge + active mode pills (derived live from Flags & query_mode)
	local flag_info = parse.parse_flags_info(state.flags)
	local title = "Search & Replace"
	if state.mode == "search" then
		title = "Search"
	elseif state.mode == "files" then
		title = "Files"
	end
	local top_chunks = {
		{ "◆ ", "RgReplaceLabelIcon" },
		{ title, "RgReplaceTitle" },
		{ "  ", nil },
	}
	if state.scope == "file" then
		table.insert(top_chunks, { " ● FILE ", "RgReplaceBadgeFile" })
		table.insert(top_chunks, { " " .. parse.short_display_path(state.source_file, state.cwd), "RgReplaceFilePath" })
	else
		table.insert(top_chunks, { " ● REPO ", "RgReplaceBadgeRepo" })
	end
	table.insert(top_chunks, { "  ", nil })

	local q_label = parse.format_query_mode_label(state.query_mode, flag_info.fixed_strings)
	local q_active = (state.query_mode == "or" or state.query_mode == "and" or flag_info.fixed_strings)
	table.insert(top_chunks, {
		"[" .. q_label .. "]",
		q_active and "RgReplaceBadgeActive" or "RgReplaceBadgeDim",
	})
	table.insert(top_chunks, { " ", nil })
	table.insert(top_chunks, {
		"[" .. parse.format_case_label(flag_info.case_mode) .. "]",
		flag_info.case_mode ~= "smart" and "RgReplaceBadgeActive" or "RgReplaceBadgeDim",
	})
	if state.unique and state.mode ~= "files" then
		table.insert(top_chunks, { " ", nil })
		table.insert(top_chunks, { "[Unique]", "RgReplaceBadgeActive" })
	end
	if flag_info.word then
		table.insert(top_chunks, { " ", nil })
		table.insert(top_chunks, { "[Word]", "RgReplaceBadgeActive" })
	end
	if flag_info.hidden then
		table.insert(top_chunks, { " ", nil })
		table.insert(top_chunks, { "[Hidden]", "RgReplaceBadgeActive" })
	end
	if flag_info.no_ignore then
		table.insert(top_chunks, { " ", nil })
		table.insert(top_chunks, { "[No Ignore]", "RgReplaceBadgeActive" })
	end
	add_chunked_line(top_chunks)

	-- Line 2: Rule
	add_chunked_line({ { string.rep("─", math.max(10, width - 2)), "RgReplaceSeparator" } })

	-- Labeled input fields
	for _, f in ipairs(M.field_defs(state)) do
		add_chunked_line({ { f.label, "RgReplaceLabel" } })
		table.insert(lines, state[f.key] or "")
	end

	-- Target selector row (always visible in both File and Repo scopes; press <CR> to change)
	local target_label
	if state.scope == "file" then
		target_label = parse.short_display_path(state.source_file, state.cwd)
	elseif state.paths and not state.paths:match("^%s*$") then
		local count = #parse.parse_paths(state.paths)
		target_label = count == 1 and state.paths or string.format("%d selected paths", count)
	else
		target_label = "Whole Repo"
	end
	add_chunked_line({
		{ "Target ", "RgReplaceBadgeDim" },
		{ "│ ", "RgReplaceGutter" },
		{ target_label, "RgReplaceFilePath" },
	})

	return lines, hls
end

--- Apply sign gutter icons and empty-field placeholders (extmarks only; never touches text).
function M.render_input_decorations(state, header_hls)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	local buf = state.buf
	vim.api.nvim_buf_clear_namespace(buf, NS_UI, 0, -1)

	if header_hls then
		state.cached_header_hls = header_hls
	end
	for _, hl in ipairs(state.cached_header_hls or {}) do
		local line_str = vim.api.nvim_buf_get_lines(buf, hl[1], hl[1] + 1, false)[1] or ""
		local col_end = math.min(hl[3], #line_str)
		if col_end > hl[2] then
			vim.api.nvim_buf_set_extmark(buf, NS_UI, hl[1], hl[2], {
				end_col = col_end,
				hl_group = hl[4],
			})
		end
	end

	for _, f in ipairs(M.field_defs(state)) do
		local row0 = f.row - 1
		local text = vim.api.nvim_buf_get_lines(buf, row0, row0 + 1, false)[1] or ""
		vim.api.nvim_buf_set_extmark(buf, NS_UI, row0, 0, {
			sign_text = "❯",
			sign_hl_group = "RgReplaceLabelIcon",
			right_gravity = false,
		})
		if text == "" and f.placeholder then
			vim.api.nvim_buf_set_extmark(buf, NS_UI, row0, 0, {
				virt_text = { { f.placeholder, "RgReplacePlaceholder" } },
				virt_text_pos = "eol",
			})
		end
	end
end

--- Rewrite the pinned header/form buffer cleanly and fit the form window height.
function M.render_header(state)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	local buf = state.buf
	local width = M.get_win_width(state.win)
	local header_lines, header_hls = build_header_section(state, width)

	state.is_rendering = true
	local was_mod = vim.bo[buf].modifiable
	vim.bo[buf].modifiable = true

	vim.api.nvim_buf_set_lines(buf, 0, -1, false, header_lines)
	M.render_input_decorations(state, header_hls)

	if vim.api.nvim_win_is_valid(state.win) then
		local desired_height = math.min(#header_lines, math.max(3, vim.o.lines - 6))
		pcall(vim.api.nvim_win_set_height, state.win, desired_height)
		local cur = vim.api.nvim_win_get_cursor(state.win)
		if cur[1] > #header_lines then
			vim.api.nvim_win_set_cursor(state.win, { #header_lines, 0 })
		end
	end

	vim.bo[buf].modifiable = was_mod
	state.last_render_tick = vim.api.nvim_buf_get_changedtick(buf)
	state.last_width = width
	state.is_rendering = false
	M.sync_modifiable(state)
end

local function count_marked_files(state)
	local n = 0
	for _, v in pairs(state.marked_files or {}) do
		if v then
			n = n + 1
		end
	end
	return n
end

local function build_status(state)
	local text
	local hl = "RgReplaceStatus"
	local res = state.results
	local has_results = res and (res.total_files > 0 or res.total_matches > 0)

	if state.last_error then
		text = "✕ " .. state.last_error
		hl = "RgReplaceStatusError"
	elseif state.is_searching then
		text = "⠋ Searching..."
		hl = "RgReplaceStatus"
	elseif state.last_banner then
		text = "✓ " .. state.last_banner
		hl = "RgReplaceStatusOk"
	elseif state.search == "" then
		return nil, nil
	elseif not has_results then
		text = "No matches found"
		hl = "RgReplaceStatusWarn"
	elseif state.mode == "files" then
		local file_word = res.total_files == 1 and "file" or "files"
		local match_word = res.total_matches == 1 and "match" or "matches"
		local marked = count_marked_files(state)
		local marked_suffix = marked > 0 and string.format(" · %d marked", marked) or ""
		if res.total_matches > 0 then
			text = string.format("%d %s (%d %s)%s", res.total_files, file_word, res.total_matches, match_word, marked_suffix)
		else
			text = string.format("%d %s matched%s", res.total_files, file_word, marked_suffix)
		end
		hl = marked > 0 and "RgReplaceStatusOk" or "RgReplaceStatus"
	elseif state.mode == "search" then
		local match_word = res.total_matches == 1 and "match" or "matches"
		local file_word = res.total_files == 1 and "file" or "files"
		local suffix = state.unique and " · unique" or ""
		text = string.format("%d %s in %d %s%s", res.total_matches, match_word, res.total_files, file_word, suffix)
		hl = "RgReplaceStatus"
	else
		local match_word = res.total_matches == 1 and "match" or "matches"
		local file_word = res.total_files == 1 and "file" or "files"
		if state.query_mode == "and" then
			text = string.format("%d %s in %d %s · AND (search only)", res.total_matches, match_word, res.total_files, file_word)
			hl = "RgReplaceStatusWarn"
		elseif state.replace ~= "" then
			local rep_word = res.total_matches == 1 and "replacement" or "replacements"
			text = string.format(
				"%d %s in %d %s · %d %s ready",
				res.total_matches,
				match_word,
				res.total_files,
				file_word,
				res.total_matches,
				rep_word
			)
			hl = "RgReplaceStatusOk"
		else
			text = string.format("%d %s in %d %s", res.total_matches, match_word, res.total_files, file_word)
			hl = "RgReplaceStatus"
		end
	end

	return text, hl
end

local function escape_statusline(str)
	return (str:gsub("%%", "%%%%"))
end

--- Render the pinned status winbar and scrollable results / diff preview in the results split.
function M.render_results(state)
	local buf = state.results_buf
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end

	local width = M.get_win_width(state.results_win or state.win)
	local out_lines = {}
	local highlights = {}
	local line_targets = {}

	local status_text, status_hl = build_status(state)
	if state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
		if status_text then
			local bar = string.format("  %%#%s#%s%%*", status_hl, escape_statusline(status_text))
			if state.results and state.results.total_files > 0 and not state.is_searching and not state.last_error then
				bar = bar .. "%=%#RgReplaceHint#p: fzf-lua  %*"
			end
			vim.wo[state.results_win].winbar = bar
		else
			vim.wo[state.results_win].winbar = ""
		end
	end

	local res = state.results
	local show_diff = (state.mode == nil or state.mode == "replace")
		and state.replace ~= ""
		and state.query_mode ~= "and"

	if state.search == "" then
		table.insert(out_lines, render_results.empty_hint(state))
		table.insert(highlights, { 0, 0, -1, "RgReplaceHint" })
	elseif not state.last_error and res and state.mode == "files" and res.total_files > 0 then
		render_results.append_files_view(state, res, out_lines, highlights, line_targets)
	elseif not state.last_error and res and res.total_matches > 0 then
		render_results.append_matches_view(state, res, show_diff, out_lines, highlights, line_targets)
	else
		table.insert(out_lines, "")
	end

	state.line_targets = line_targets

	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, out_lines)

	vim.api.nvim_buf_clear_namespace(buf, NS_RESULTS, 0, -1)
	for _, hl in ipairs(highlights) do
		local row = hl[1]
		local col_start = hl[2]
		local col_end = hl[3]
		local hl_group = hl[4]
		local line_str = out_lines[row + 1] or ""
		if col_end == -1 then
			col_end = #line_str
		end
		if col_end > col_start and col_end <= #line_str then
			vim.api.nvim_buf_set_extmark(buf, NS_RESULTS, row, col_start, {
				end_col = col_end,
				hl_group = hl_group,
			})
		end
	end

	vim.bo[buf].modifiable = false
	state.last_width = width
end

--- Read current input field values from the pinned form buffer, repairing structure if lines were added/deleted.
function M.read_inputs(state)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	local buf = state.buf
	local defs = M.field_defs(state)
	local expected_lines = M.target_row(state)
	local actual_lines = vim.api.nvim_buf_line_count(buf)

	if actual_lines ~= expected_lines then
		local cur_row = vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_cursor(state.win)[1] or M.ROW_SEARCH
		local closest = defs[1]
		for _, f in ipairs(defs) do
			if cur_row >= f.row - 1 then
				closest = f
			end
		end
		if actual_lines < expected_lines then
			state[closest.key] = ""
		elseif actual_lines > expected_lines then
			local diff = actual_lines - expected_lines
			local start_r = math.max(M.ROW_SEARCH, math.min(cur_row - diff, closest.row))
			local joined = table.concat(vim.api.nvim_buf_get_lines(buf, start_r - 1, start_r + diff, false), " ")
			state[closest.key] = joined
		end
		M.render_header(state)
		return
	end

	for _, f in ipairs(defs) do
		state[f.key] = vim.api.nvim_buf_get_lines(buf, f.row - 1, f.row, false)[1] or ""
	end
end

function M.snapshot_inputs(state)
	return {
		search = state.search,
		replace = state.replace,
		files_filter = state.files_filter,
		paths = state.paths,
		flags = state.flags,
	}
end

function M.inputs_changed(state, prev)
	return state.search ~= prev.search
		or state.replace ~= prev.replace
		or state.files_filter ~= prev.files_filter
		or state.paths ~= prev.paths
		or state.flags ~= prev.flags
end

return M
