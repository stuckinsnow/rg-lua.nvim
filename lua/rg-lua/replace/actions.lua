local M = {}

local engine = require("rg-lua.replace.engine")
local parse = require("rg-lua.replace.parse")
local render = require("rg-lua.replace.render")

-- Overridable hooks (for testing / non-fzf fallback)
M._confirm = function(msg, choices, default)
	return vim.fn.confirm(msg, choices, default)
end

M._input = function(prompt, default)
	return vim.fn.input(prompt, default or "")
end

function M.is_normal_window(win)
	return win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_config(win).relative == ""
end

local function is_panel_win(state, win)
	return win == state.win or win == state.results_win
end

local function focus_target_window(state)
	local rg_lua = require("rg-lua")
	if rg_lua.config.use_main_buffer then
		return
	end
	local target_win = nil
	if M.is_normal_window(state.source_win) and not is_panel_win(state, state.source_win) then
		target_win = state.source_win
	else
		for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			if not is_panel_win(state, w) and M.is_normal_window(w) then
				target_win = w
				break
			end
		end
	end
	if target_win then
		vim.api.nvim_set_current_win(target_win)
	else
		vim.cmd("leftabove vertical split")
	end
end

function M.focus_results(state, row)
	if not state.results_win or not vim.api.nvim_win_is_valid(state.results_win) then
		return
	end
	vim.api.nvim_set_current_win(state.results_win)
	if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
		local max_row = math.max(1, vim.api.nvim_buf_line_count(state.results_buf))
		local target = math.max(1, math.min(row or render.first_result_row(state) or 1, max_row))
		vim.api.nvim_win_set_cursor(state.results_win, { target, 0 })
	end
end

function M.focus_form(state, row, start_insert)
	if not state.win or not vim.api.nvim_win_is_valid(state.win) then
		return
	end
	vim.api.nvim_set_current_win(state.win)
	local target = row or render.ROW_SEARCH
	local max_row = math.max(1, vim.api.nvim_buf_line_count(state.buf))
	target = math.max(1, math.min(target, max_row))
	local line_text = vim.api.nvim_buf_get_lines(state.buf, target - 1, target, false)[1] or ""
	vim.api.nvim_win_set_cursor(state.win, { target, start_insert and #line_text or 0 })
	vim.fn.winrestview({ topline = 1 })
	render.sync_modifiable(state)
	if start_insert and #vim.api.nvim_list_uis() > 0 then
		vim.cmd("startinsert!")
	end
end

local function resolve_file_path(path, cwd)
	if vim.startswith(path, "/") then
		return vim.fs.normalize(path)
	end
	if vim.fn.filereadable(path) == 1 then
		return path
	end
	local base = cwd and cwd ~= "" and cwd or vim.fn.getcwd()
	local clean = path:gsub("^%./", "")
	return vim.fs.normalize(base .. "/" .. clean)
end

function M.jump_to_target(state, target)
	if not target or (target.kind ~= "file" and target.kind ~= "match") then
		return
	end

	focus_target_window(state)

	if state.scope == "file" and state.source_buf and vim.api.nvim_buf_is_valid(state.source_buf) then
		vim.api.nvim_win_set_buf(0, state.source_buf)
	else
		local filepath = resolve_file_path(target.file, state.cwd)
		if vim.fn.filereadable(filepath) == 0 then
			vim.notify("File not readable: " .. target.file, vim.log.levels.ERROR)
			return
		end
		vim.cmd("edit " .. vim.fn.fnameescape(filepath))
	end

	local line_count = vim.api.nvim_buf_line_count(0)
	local lnum = math.max(1, math.min(target.lnum or 1, line_count))
	local col = target.col or 0
	local line_text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ""
	col = math.max(0, math.min(col, math.max(0, #line_text - 1)))
	vim.api.nvim_win_set_cursor(0, { lnum, col })
	vim.cmd("normal! zvzz")
end

--- Open one or more files (first in source window at its first match, rest via :badd).
---@param state table
---@param entries table[] list of { path = string, lnum = integer|nil, col = integer|nil }
function M.open_files(state, entries)
	if not entries or #entries == 0 then
		return
	end

	focus_target_window(state)

	local opened = 0
	for _, entry in ipairs(entries) do
		local filepath = resolve_file_path(entry.path, state.cwd)
		if vim.fn.filereadable(filepath) == 0 then
			vim.notify("File not readable: " .. entry.path, vim.log.levels.ERROR)
		else
			opened = opened + 1
			if opened == 1 then
				vim.cmd("edit " .. vim.fn.fnameescape(filepath))
				local line_count = vim.api.nvim_buf_line_count(0)
				local lnum = math.max(1, math.min(entry.lnum or 1, line_count))
				local col = entry.col or 0
				local line_text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ""
				col = math.max(0, math.min(col, math.max(0, #line_text - 1)))
				vim.api.nvim_win_set_cursor(0, { lnum, col })
				vim.cmd("normal! zvzz")

				if state.search and state.search ~= "" then
					local _, terms = parse.build_query_pattern(state.search, state.query_mode)
					if #terms > 0 then
						local escaped = {}
						for _, t in ipairs(terms) do
							table.insert(escaped, vim.fn.escape(t, "\\/"))
						end
						vim.fn.setreg("/", "\\V" .. table.concat(escaped, "\\|"))
					else
						vim.fn.setreg("/", state.search)
					end
					vim.opt.hlsearch = true
				end
			else
				vim.cmd("badd " .. vim.fn.fnameescape(filepath))
			end
		end
	end

	if opened > 1 then
		vim.notify(string.format("Opened %d files (use :ls to see buffers)", opened), vim.log.levels.INFO)
	end
end

local function count_replacements(file_groups)
	local total = 0
	for _, group in ipairs(file_groups) do
		for _, m in ipairs(group.matches) do
			total = total + #m.submatches
		end
	end
	return total
end

local function apply_file_groups(state, file_groups, run_search)
	local summary = engine.execute_replacements(file_groups, {
		scope = state.scope,
		source_buf = state.source_buf,
		cwd = state.cwd,
	})

	if #summary.errors > 0 then
		vim.notify("Replacement errors:\n" .. table.concat(summary.errors, "\n"), vim.log.levels.ERROR)
	end

	if summary.replacements > 0 then
		local r_word = summary.replacements == 1 and "replacement" or "replacements"
		local f_word = summary.files == 1 and "file" or "files"
		local msg = string.format("Made %d %s in %d %s", summary.replacements, r_word, summary.files, f_word)
		state.last_banner = msg
		vim.notify(msg, vim.log.levels.INFO)
	else
		vim.notify("No replacements were applied", vim.log.levels.WARN)
	end

	run_search(state)
end

local function build_confirm_prompt(state, count, context_label)
	local word = count == 1 and "replacement" or "replacements"
	if state.replace == "" then
		if context_label and context_label ~= "" then
			return string.format("Are you sure you want to make %d %s (deleting in %s)?", count, word, context_label)
		end
		return string.format("Are you sure you want to make %d %s (deleting matched text)?", count, word)
	elseif context_label and context_label ~= "" then
		return string.format("Are you sure you want to make %d %s (%s)?", count, word, context_label)
	end
	return string.format("Are you sure you want to make %d %s?", count, word)
end

function M.confirm_and_replace(state, file_groups, context_label, run_search)
	if state.is_searching then
		vim.notify("Search is still running, please wait...", vim.log.levels.WARN)
		return
	end

	local total_replacements = count_replacements(file_groups)
	if total_replacements == 0 then
		vim.notify("No replacements to make", vim.log.levels.INFO)
		return
	end

	local word = total_replacements == 1 and "replacement" or "replacements"
	local prompt = build_confirm_prompt(state, total_replacements, context_label)

	local ok, fzf = pcall(require, "fzf-lua")
	if ok and #vim.api.nvim_list_uis() > 0 then
		fzf.fzf_exec({
			"No  — cancel",
			string.format("Yes — make %d %s", total_replacements, word),
		}, {
			prompt = prompt .. " > ",
			winopts = { height = 0.2, width = 0.65, row = 0.4 },
			fzf_opts = { ["--no-info"] = true },
			actions = {
				["default"] = function(selected)
					if selected and selected[1] and vim.startswith(selected[1], "Yes") then
						apply_file_groups(state, file_groups, run_search)
					else
						vim.notify("Replacement cancelled", vim.log.levels.INFO)
					end
				end,
			},
		})
		return
	end

	local choice = M._confirm(prompt, "&Yes\n&No", 2)
	if choice ~= 1 then
		vim.notify("Replacement cancelled", vim.log.levels.INFO)
		return
	end

	apply_file_groups(state, file_groups, run_search)
end

--- Contextual replace:
--- - On a specific match line: replaces JUST that line (or offers line / file / all via fzf-lua)
--- - On a file header: replaces JUST that file
--- - Otherwise (or force_all): replaces all matches
function M.trigger_contextual_replace(state, force_all, run_search)
	render.read_inputs(state)
	if state.mode ~= nil and state.mode ~= "replace" then
		vim.notify("Switch to Replace mode (<leader>\\m or <leader>\\r) to apply replacements", vim.log.levels.INFO)
		return
	end
	if state.query_mode == "and" then
		vim.notify("AND mode matches whole lines — switch query mode (<leader>\\a) to Pattern or OR to replace", vim.log.levels.WARN)
		return
	end
	if state.is_searching then
		vim.notify("Search is still running, please wait...", vim.log.levels.WARN)
		return
	end
	if not state.results or state.results.total_matches == 0 then
		vim.notify("No matches to replace", vim.log.levels.INFO)
		return
	end

	local all_count = state.results.total_matches
	local all_ctx = state.scope == "file" and parse.short_display_path(state.source_file, state.cwd)
		or string.format("across %d %s", state.results.total_files, state.results.total_files == 1 and "file" or "files")

	if force_all then
		M.confirm_and_replace(state, state.results.files, all_ctx, run_search)
		return
	end

	local target = nil
	if vim.api.nvim_get_current_win() == state.results_win then
		local row = vim.api.nvim_win_get_cursor(state.results_win)[1]
		target = state.line_targets[row]
	end

	if target and target.kind == "match" and target.match then
		local single_group = {
			{
				path = target.file,
				matches = { target.match },
				match_count = #target.match.submatches,
			},
		}
		local line_count = #target.match.submatches
		local line_label = string.format("%s:%d", parse.short_display_path(target.file, state.cwd), target.lnum)
		local line_word = line_count == 1 and "replacement" or "replacements"

		local ok, fzf = pcall(require, "fzf-lua")
		if ok and #vim.api.nvim_list_uis() > 0 and all_count > line_count then
			local options = {
				"No — cancel",
				string.format("This line — make %d %s (%s)", line_count, line_word, line_label),
			}
			local file_count = target.file_group and target.file_group.match_count or line_count
			local file_label = parse.short_display_path(target.file, state.cwd)
			if target.file_group and file_count > line_count and file_count < all_count then
				table.insert(
					options,
					string.format(
						"This file — make %d %s (%s)",
						file_count,
						file_count == 1 and "replacement" or "replacements",
						file_label
					)
				)
			end
			table.insert(
				options,
				string.format(
					"All matches — make %d %s (%s)",
					all_count,
					all_count == 1 and "replacement" or "replacements",
					all_ctx
				)
			)

			fzf.fzf_exec(options, {
				prompt = string.format("Replace at %s > ", line_label),
				winopts = { height = 0.25, width = 0.65, row = 0.4 },
				fzf_opts = { ["--no-info"] = true },
				actions = {
					["default"] = function(selected)
						local pick = selected and selected[1] or ""
						if vim.startswith(pick, "This line") then
							apply_file_groups(state, single_group, run_search)
						elseif vim.startswith(pick, "This file") and target.file_group then
							apply_file_groups(state, { target.file_group }, run_search)
						elseif vim.startswith(pick, "All matches") then
							apply_file_groups(state, state.results.files, run_search)
						else
							vim.notify("Replacement cancelled", vim.log.levels.INFO)
						end
					end,
				},
			})
			return
		end

		M.confirm_and_replace(state, single_group, line_label, run_search)
		return
	end

	if target and target.kind == "file" and target.file_group then
		local file_label = parse.short_display_path(target.file, state.cwd)
		M.confirm_and_replace(state, { target.file_group }, file_label, run_search)
		return
	end

	M.confirm_and_replace(state, state.results.files, all_ctx, run_search)
end

function M.maybe_prefill_filetype(state)
	if state.files_filter and state.files_filter ~= "" then
		return
	end
	if state.mode == "search" or state.mode == "files" then
		return
	end
	local rg_lua = require("rg-lua")
	if not rg_lua.config.prefill_filetype then
		return
	end
	if state.source_buf and vim.api.nvim_buf_is_valid(state.source_buf) and vim.bo[state.source_buf].buftype == "" then
		local ext = vim.fn.fnamemodify(state.source_file or "", ":e")
		if ext ~= "" then
			state.files_filter = "*." .. ext
		end
	end
end

--- Switch panel mode between "search", "files", and "replace".
function M.set_mode(state, new_mode, run_search, opts)
	opts = opts or {}
	render.read_inputs(state)
	if state.mode == new_mode then
		return
	end
	state.mode = new_mode
	state.last_banner = nil
	render.render_header(state)
	if opts.focus_replace and new_mode == "replace" then
		M.focus_form(state, render.ROW_REPLACE, opts.start_insert)
	end
	run_search(state)
end

function M.cycle_mode(state, run_search)
	local next_map = {
		search = "files",
		files = "replace",
		replace = "search",
	}
	local next_mode = next_map[state.mode or "replace"] or "search"
	M.set_mode(state, next_mode, run_search)
end

function M.cycle_query_mode(state, run_search)
	render.read_inputs(state)
	local next_map = {
		pattern = "or",
		["or"] = "and",
		["and"] = "pattern",
	}
	state.query_mode = next_map[state.query_mode or "pattern"] or "or"
	state.last_banner = nil
	render.render_header(state)
	run_search(state)
end

function M.toggle_unique(state, run_search)
	render.read_inputs(state)
	state.unique = not state.unique
	state.last_banner = nil
	render.render_header(state)
	run_search(state)
end

function M.toggle_scope(state, run_search)
	if state.scope == "repo" then
		if
			(not state.source_buf or not vim.api.nvim_buf_is_valid(state.source_buf))
			and (not state.source_file or state.source_file == "")
		then
			vim.notify("No source file available for current-file scope", vim.log.levels.WARN)
			return
		end
		state.scope = "file"
	else
		state.scope = "repo"
		M.maybe_prefill_filetype(state)
	end

	state.last_banner = nil
	render.render_header(state)
	run_search(state)
end

function M.move_field(state, delta, insert_mode)
	if not state.win or not vim.api.nvim_win_is_valid(state.win) then
		return
	end
	if vim.api.nvim_get_current_win() ~= state.win then
		vim.api.nvim_set_current_win(state.win)
	end
	local rows = render.input_rows(state)
	if not insert_mode then
		table.insert(rows, render.target_row(state))
	end
	local cur_row = vim.api.nvim_win_get_cursor(state.win)[1]
	local idx = nil
	for i, r in ipairs(rows) do
		if r == cur_row then
			idx = i
			break
		end
	end

	local target_row
	if idx then
		target_row = rows[((idx - 1 + delta) % #rows) + 1]
	elseif delta > 0 then
		target_row = rows[1]
		for _, r in ipairs(rows) do
			if r > cur_row then
				target_row = r
				break
			end
		end
	else
		target_row = rows[#rows]
		for i = #rows, 1, -1 do
			if rows[i] < cur_row then
				target_row = rows[i]
				break
			end
		end
	end

	local line_text = vim.api.nvim_buf_get_lines(state.buf, target_row - 1, target_row, false)[1] or ""
	vim.api.nvim_win_set_cursor(0, { target_row, insert_mode and #line_text or 0 })
	if vim.api.nvim_win_is_valid(state.win) then
		vim.fn.winrestview({ topline = 1 })
	end
	render.sync_modifiable(state)
end

return M
