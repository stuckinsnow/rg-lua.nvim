local M = {}

local parse = require("rg-lua.replace.parse")

local MAX_DISPLAY_LINES = 400

function M.empty_hint(state)
	if state.mode == "files" then
		return "Enter space-separated terms above and press <Esc> to find matching files."
	elseif state.mode == "search" then
		if state.query_mode == "or" or state.query_mode == "and" then
			return "Enter space-separated terms above and press <Esc> to search."
		end
		return "Enter a search pattern above and press <Esc> to search."
	end
	return "Enter a search pattern above and press <Esc> to preview matches."
end

--- Append compact file list lines for Files mode.
function M.append_files_view(state, res, out_lines, highlights, line_targets)
	local displayed_files = 0
	local truncated = false
	local marked_map = state.marked_files or {}

	for _, file_group in ipairs(res.files) do
		if displayed_files >= MAX_DISPLAY_LINES then
			truncated = true
			break
		end
		displayed_files = displayed_files + 1

		local display_path = parse.short_display_path(file_group.path, state.cwd)
		local is_marked = marked_map[file_group.path] == true
		local prefix = is_marked and "✓ " or "▸ "
		local prefix_hl = is_marked and "RgReplaceMark" or "RgReplaceFileIcon"
		local count_badge = ""
		if file_group.match_count > 0 then
			count_badge = string.format(
				"  (%d %s)",
				file_group.match_count,
				file_group.match_count == 1 and "match" or "matches"
			)
		end
		local header_line = prefix .. display_path .. count_badge
		local row_off = #out_lines
		table.insert(out_lines, header_line)

		table.insert(highlights, { row_off, 0, #prefix, prefix_hl })
		table.insert(highlights, { row_off, #prefix, #prefix + #display_path, "RgReplaceFilePath" })
		if #count_badge > 0 then
			table.insert(highlights, { row_off, #prefix + #display_path, #header_line, "RgReplaceFileCount" })
		end

		local first_match = file_group.matches[1]
		line_targets[row_off + 1] = {
			kind = "file",
			file = file_group.path,
			lnum = first_match and first_match.lnum or 1,
			col = first_match and first_match.submatches and first_match.submatches[1] and first_match.submatches[1].start
				or 0,
			file_group = file_group,
		}
	end

	if truncated then
		local remaining_files = res.total_files - displayed_files
		if remaining_files > 0 then
			local trunc_off = #out_lines
			table.insert(
				out_lines,
				string.format("… and %d more matching files (press p for fzf picker or refine search)", remaining_files)
			)
			table.insert(highlights, { trunc_off, 0, -1, "RgReplaceHint" })
		end
	end

	table.insert(out_lines, "")
	local footer_off = #out_lines
	table.insert(out_lines, "<CR> open · m mark · O open marked/all · p fzf picker · s save")
	table.insert(highlights, { footer_off, 0, -1, "RgReplaceHint" })
end

--- Append grouped match lines (with optional inline diff preview) for Search and Replace modes.
function M.append_matches_view(state, res, show_diff, out_lines, highlights, line_targets)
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
		line_targets[row_off + 1] = {
			kind = "file",
			file = file_group.path,
			lnum = first_match and first_match.lnum or 1,
			col = first_match and first_match.submatches and first_match.submatches[1] and first_match.submatches[1].start
				or 0,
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

				line_targets[del_off + 1] = {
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

				line_targets[add_off + 1] = {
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

				line_targets[m_off + 1] = {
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
			local trunc_msg
			if state.mode == "search" then
				trunc_msg = string.format(
					"… and %d more matching lines (%d total matches — refine search or press s to save all)",
					remaining_lines,
					res.total_matches
				)
			else
				trunc_msg = string.format(
					"… and %d more matching lines (%d total replacements — refine search or press <leader>\\r)",
					remaining_lines,
					res.total_matches
				)
			end
			table.insert(out_lines, trunc_msg)
			table.insert(highlights, { trunc_off, 0, -1, "RgReplaceHint" })
		end
	end
end

return M
