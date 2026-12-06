local M = {}

local parse = require("rg-lua.replace.parse")

local NS_UI = vim.api.nvim_create_namespace("rg_lua_replace_ui")
local NS_RESULTS = vim.api.nvim_create_namespace("rg_lua_replace_results")
local NS_SEP = vim.api.nvim_create_namespace("rg_lua_replace_sep")

local MAX_DISPLAY_LINES = 400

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

function M.field_defs(state)
	if state.scope == "repo" then
		return {
			{ key = "search", row = 4, label = "Search", placeholder = "type search pattern (Esc to search)..." },
			{ key = "replace", row = 6, label = "Replace", placeholder = "replacement text (empty = search only)..." },
			{
				key = "files_filter",
				row = 8,
				label = "Filetype / Files Filter",
				placeholder = "e.g. *.tsx, .lua, lua, !*test*...",
			},
			{
				key = "paths",
				row = 10,
				label = "Paths",
				placeholder = "dirs or files e.g. lua/ src/app.lua (empty = whole repo)...",
			},
			{
				key = "flags",
				row = 12,
				label = "Flags",
				placeholder = "rg flags e.g. -i (ignore case), -F (fixed), -w, --hidden...",
			},
		}
	end
	return {
		{ key = "search", row = 4, label = "Search", placeholder = "type search pattern (Esc to search)..." },
		{ key = "replace", row = 6, label = "Replace", placeholder = "replacement text (empty = search only)..." },
		{
			key = "flags",
			row = 8,
			label = "Flags",
			placeholder = "rg flags e.g. -i (ignore case), -F (fixed), -w...",
		},
	}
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

-- 1-based row index of the Target selector line (always shown right above the status divider)
function M.target_row(state)
	return state.scope == "repo" and 13 or 9
end

-- 0-based row index of the status divider line
function M.sep_row_0(state)
	return state.scope == "repo" and 13 or 9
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

function M.get_sep_row(state)
	if not state.sep_mark or not vim.api.nvim_buf_is_valid(state.buf) then
		return nil
	end
	local pos = vim.api.nvim_buf_get_extmark_by_id(state.buf, NS_SEP, state.sep_mark, {})
	if pos and #pos >= 1 then
		return pos[1]
	end
	return nil
end

function M.set_sep_mark(state, row)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	vim.api.nvim_buf_clear_namespace(state.buf, NS_SEP, 0, -1)
	state.sep_mark = vim.api.nvim_buf_set_extmark(state.buf, NS_SEP, row, 0, {
		right_gravity = true,
	})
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

	-- Line 1: Title + scope badge + active mode pills (derived live from Flags)
	local flag_info = parse.parse_flags_info(state.flags)
	local top_chunks = {
		{ "◆ ", "RgReplaceLabelIcon" },
		{ "Search & Replace", "RgReplaceTitle" },
		{ "  ", nil },
	}
	if state.scope == "file" then
		table.insert(top_chunks, { " ● FILE ", "RgReplaceBadgeFile" })
		table.insert(top_chunks, { " " .. parse.short_display_path(state.source_file, state.cwd), "RgReplaceFilePath" })
	else
		table.insert(top_chunks, { " ● REPO ", "RgReplaceBadgeRepo" })
	end
	table.insert(top_chunks, { "  ", nil })
	table.insert(top_chunks, {
		flag_info.fixed_strings and "[Fixed]" or "[Regex]",
		flag_info.fixed_strings and "RgReplaceBadgeActive" or "RgReplaceBadgeDim",
	})
	table.insert(top_chunks, { " ", nil })
	table.insert(top_chunks, {
		"[" .. parse.format_case_label(flag_info.case_mode) .. "]",
		flag_info.case_mode ~= "smart" and "RgReplaceBadgeActive" or "RgReplaceBadgeDim",
	})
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
	add_chunked_line({ { string.rep("─", math.max(10, width - 3)), "RgReplaceSeparator" } })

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

--- Rewrite the header/label/input section cleanly.
function M.render_header(state, replace_range_end)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	local buf = state.buf
	local width = M.get_win_width(state.win)
	local header_lines, header_hls = build_header_section(state, width)
	local end_row = replace_range_end or M.sep_row_0(state)

	state.is_rendering = true
	local was_mod = vim.bo[buf].modifiable
	vim.bo[buf].modifiable = true

	local cur_total = vim.api.nvim_buf_line_count(buf)
	if end_row > cur_total then
		end_row = cur_total
	end
	vim.api.nvim_buf_set_lines(buf, 0, end_row, false, header_lines)
	M.set_sep_mark(state, #header_lines)
	M.render_input_decorations(state, header_hls)

	vim.bo[buf].modifiable = was_mod
	state.last_render_tick = vim.api.nvim_buf_get_changedtick(buf)
	state.last_width = width
	state.is_rendering = false
	M.sync_modifiable(state)
end

local function build_status_line(state, width)
	local text
	local hl = "RgReplaceStatus"

	if state.last_error then
		text = " ✕ " .. state.last_error .. " "
		hl = "RgReplaceStatusError"
	elseif state.is_searching then
		text = " ⠋ Searching... "
		hl = "RgReplaceStatus"
	elseif state.last_banner then
		text = " ✓ " .. state.last_banner .. " "
		hl = "RgReplaceStatusOk"
	elseif state.search == "" then
		text = " Ready "
		hl = "RgReplaceBadgeDim"
	elseif not state.results or state.results.total_matches == 0 then
		text = " No matches found "
		hl = "RgReplaceStatusWarn"
	else
		local r = state.results
		local match_word = r.total_matches == 1 and "match" or "matches"
		local file_word = r.total_files == 1 and "file" or "files"
		if state.replace ~= "" then
			local rep_word = r.total_matches == 1 and "replacement" or "replacements"
			text = string.format(
				" %d %s in %d %s · %d %s ready ",
				r.total_matches,
				match_word,
				r.total_files,
				file_word,
				r.total_matches,
				rep_word
			)
			hl = "RgReplaceStatusOk"
		else
			text = string.format(" %d %s in %d %s ", r.total_matches, match_word, r.total_files, file_word)
			hl = "RgReplaceStatus"
		end
	end

	local left_rule = "──"
	local remaining = math.max(2, width - vim.fn.strdisplaywidth(left_rule) - vim.fn.strdisplaywidth(text) - 3)
	local right_rule = string.rep("─", remaining)
	return left_rule, text, right_rule, hl
end

--- Render the status divider and grouped results / diff preview below the input form.
function M.render_results(state)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end

	local buf = state.buf
	local width = M.get_win_width(state.win)
	local sep_row = M.sep_row_0(state)
	local out_lines = {}
	local highlights = {}
	local line_targets = {}

	local left_rule, status_text, right_rule, status_hl = build_status_line(state, width)
	local divider_line = left_rule .. status_text .. right_rule
	table.insert(out_lines, divider_line)
	table.insert(highlights, { 0, 0, #left_rule, "RgReplaceSeparator" })
	table.insert(highlights, { 0, #left_rule, #left_rule + #status_text, status_hl })
	table.insert(highlights, { 0, #left_rule + #status_text, #divider_line, "RgReplaceSeparator" })

	local res = state.results
	local show_diff = state.replace ~= ""

	if state.search == "" then
		table.insert(out_lines, "")
		table.insert(out_lines, "Enter a search pattern above and press <Esc> to preview matches.")
		table.insert(highlights, { 2, 0, -1, "RgReplaceHint" })
	elseif not state.last_error and res and res.total_matches > 0 then
		table.insert(out_lines, "")
		local displayed_matches = 0
		local truncated = false

		for _, file_group in ipairs(res.files) do
			if displayed_matches >= MAX_DISPLAY_LINES then
				truncated = true
				break
			end

			local display_path = parse.short_display_path(file_group.path, state.cwd)
			local count_badge = string.format(
				"  (%d %s)",
				file_group.match_count,
				file_group.match_count == 1 and "match" or "matches"
			)
			local prefix = "▸ "
			local header_line = prefix .. display_path .. count_badge
			local row_off = #out_lines
			table.insert(out_lines, header_line)

			table.insert(highlights, { row_off, 0, #prefix, "RgReplaceFileIcon" })
			table.insert(highlights, { row_off, #prefix, #prefix + #display_path, "RgReplaceFilePath" })
			table.insert(highlights, { row_off, #prefix + #display_path, #header_line, "RgReplaceFileCount" })

			local first_match = file_group.matches[1]
			line_targets[sep_row + row_off + 1] = {
				kind = "file",
				file = file_group.path,
				lnum = first_match and first_match.lnum or 1,
				file_group = file_group,
			}

			for _, m in ipairs(file_group.matches) do
				if displayed_matches >= MAX_DISPLAY_LINES then
					truncated = true
					break
				end
				displayed_matches = displayed_matches + 1

				local lnum_str = string.format("%4d ", m.lnum)
				local gutter = "│ "

				if show_diff then
					local del_sign = "- "
					local del_prefix = lnum_str .. gutter .. del_sign
					local del_line = del_prefix .. m.text
					local del_off = #out_lines
					table.insert(out_lines, del_line)

					table.insert(highlights, { del_off, 0, #lnum_str, "RgReplaceLineNr" })
					table.insert(highlights, { del_off, #lnum_str, #lnum_str + #gutter, "RgReplaceGutter" })
					table.insert(highlights, { del_off, #lnum_str + #gutter, #del_prefix, "RgReplaceDiffSignDelete" })
					table.insert(highlights, { del_off, #del_prefix, #del_line, "RgReplaceDiffDelete" })

					for _, sm in ipairs(m.submatches) do
						local s = #del_prefix + sm.start
						local e = #del_prefix + sm["end"]
						if e > s and e <= #del_line then
							table.insert(highlights, { del_off, s, e, "RgReplaceMatchDelete" })
						end
					end

					line_targets[sep_row + del_off + 1] = {
						kind = "match",
						file = m.file,
						lnum = m.lnum,
						col = m.submatches[1] and m.submatches[1].start or 0,
						match = m,
						file_group = file_group,
					}

					local blank_lnum = string.rep(" ", #lnum_str)
					local add_sign = "+ "
					local add_prefix = blank_lnum .. gutter .. add_sign
					local add_line = add_prefix .. m.replaced
					local add_off = #out_lines
					table.insert(out_lines, add_line)

					table.insert(highlights, { add_off, #blank_lnum, #blank_lnum + #gutter, "RgReplaceGutter" })
					table.insert(highlights, { add_off, #blank_lnum + #gutter, #add_prefix, "RgReplaceDiffSignAdd" })
					table.insert(highlights, { add_off, #add_prefix, #add_line, "RgReplaceDiffAdd" })

					for _, ns in ipairs(m.new_spans or {}) do
						local s = #add_prefix + ns.start
						local e = #add_prefix + ns["end"]
						if e > s and e <= #add_line then
							table.insert(highlights, { add_off, s, e, "RgReplaceMatchAdd" })
						end
					end

					line_targets[sep_row + add_off + 1] = {
						kind = "match",
						file = m.file,
						lnum = m.lnum,
						col = m.submatches[1] and m.submatches[1].start or 0,
						match = m,
						file_group = file_group,
					}
				else
					local line_prefix = lnum_str .. gutter
					local match_line = line_prefix .. m.text
					local m_off = #out_lines
					table.insert(out_lines, match_line)

					table.insert(highlights, { m_off, 0, #lnum_str, "RgReplaceLineNr" })
					table.insert(highlights, { m_off, #lnum_str, #line_prefix, "RgReplaceGutter" })

					for _, sm in ipairs(m.submatches) do
						local s = #line_prefix + sm.start
						local e = #line_prefix + sm["end"]
						if e > s and e <= #match_line then
							table.insert(highlights, { m_off, s, e, "RgReplaceMatch" })
						end
					end

					line_targets[sep_row + m_off + 1] = {
						kind = "match",
						file = m.file,
						lnum = m.lnum,
						col = m.submatches[1] and m.submatches[1].start or 0,
						match = m,
						file_group = file_group,
					}
				end
			end

			table.insert(out_lines, "")
		end

		if truncated then
			local remaining_lines = res.total_lines - displayed_matches
			if remaining_lines > 0 then
				local trunc_off = #out_lines
				table.insert(
					out_lines,
					string.format(
						"… and %d more matching lines (%d total replacements — refine search or press <leader>\\r)",
						remaining_lines,
						res.total_matches
					)
				)
				table.insert(highlights, { trunc_off, 0, -1, "RgReplaceHint" })
			end
		end
	end

	state.line_targets = line_targets
	state.is_rendering = true

	local was_modifiable = vim.bo[buf].modifiable
	vim.bo[buf].modifiable = true

	local total_buf_lines = vim.api.nvim_buf_line_count(buf)
	if total_buf_lines < sep_row then
		local pad = {}
		for _ = 1, (sep_row - total_buf_lines) do
			table.insert(pad, "")
		end
		vim.api.nvim_buf_set_lines(buf, total_buf_lines, total_buf_lines, false, pad)
	end

	vim.api.nvim_buf_set_lines(buf, sep_row, -1, false, out_lines)
	M.set_sep_mark(state, sep_row)

	vim.api.nvim_buf_clear_namespace(buf, NS_RESULTS, 0, -1)
	for _, hl in ipairs(highlights) do
		local row = sep_row + hl[1]
		local col_start = hl[2]
		local col_end = hl[3]
		local hl_group = hl[4]
		local line_str = out_lines[hl[1] + 1] or ""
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

	vim.bo[buf].modifiable = was_modifiable
	state.last_render_tick = vim.api.nvim_buf_get_changedtick(buf)
	state.last_width = width
	state.is_rendering = false
	M.sync_modifiable(state)
end

--- Read current input field values from the fixed input rows, repairing form structure if lines were added/deleted.
function M.read_inputs(state)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	local buf = state.buf
	local defs = M.field_defs(state)
	local expected_sep = M.sep_row_0(state)
	local actual_sep = M.get_sep_row(state)

	if actual_sep and actual_sep ~= expected_sep then
		local cur_row = vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_cursor(state.win)[1] or M.ROW_SEARCH
		local closest = defs[1]
		for _, f in ipairs(defs) do
			if cur_row >= f.row - 1 then
				closest = f
			end
		end
		if actual_sep < expected_sep then
			state[closest.key] = ""
		elseif actual_sep > expected_sep then
			local diff = actual_sep - expected_sep
			local start_r = math.max(M.ROW_SEARCH, math.min(cur_row - diff, closest.row))
			local joined = table.concat(vim.api.nvim_buf_get_lines(buf, start_r - 1, start_r + diff, false), " ")
			state[closest.key] = joined
		end
		M.render_header(state, actual_sep)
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
