local M = {}

local engine = require("rg-lua.replace.engine")
local parse = require("rg-lua.replace.parse")
local render = require("rg-lua.replace.render")

-- Overridable confirm hook (for testing / non-fzf fallback)
M._confirm = function(msg, choices, default)
	return vim.fn.confirm(msg, choices, default)
end

function M.is_normal_window(win)
	return win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_config(win).relative == ""
end

function M.jump_to_target(state, target)
	if not target then
		return
	end

	local rg_lua = require("rg-lua")
	local target_win = nil

	if not rg_lua.config.use_main_buffer then
		if M.is_normal_window(state.source_win) and state.source_win ~= state.win then
			target_win = state.source_win
		else
			for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
				if w ~= state.win and M.is_normal_window(w) then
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

	if state.scope == "file" and state.source_buf and vim.api.nvim_buf_is_valid(state.source_buf) then
		vim.api.nvim_win_set_buf(0, state.source_buf)
	else
		if vim.fn.filereadable(target.file) == 0 then
			vim.notify("File not readable: " .. target.file, vim.log.levels.ERROR)
			return
		end
		vim.cmd("edit " .. vim.fn.fnameescape(target.file))
	end

	local line_count = vim.api.nvim_buf_line_count(0)
	local lnum = math.max(1, math.min(target.lnum or 1, line_count))
	local col = target.col or 0
	local line_text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ""
	col = math.max(0, math.min(col, math.max(0, #line_text - 1)))
	vim.api.nvim_win_set_cursor(0, { lnum, col })
	vim.cmd("normal! zvzz")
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

	local row = vim.api.nvim_win_get_cursor(0)[1]
	local target = state.line_targets[row]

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

local function maybe_prefill_filetype(state)
	if state.files_filter and state.files_filter ~= "" then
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

function M.toggle_scope(state, run_search)
	local old_sep = render.get_sep_row(state) or render.sep_row_0(state)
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
		maybe_prefill_filetype(state)
	end

	state.last_banner = nil
	render.render_header(state, old_sep)
	run_search(state)
end

local function set_file_target(state, abs_path, bufnr, run_search)
	local old_sep = render.get_sep_row(state) or render.sep_row_0(state)
	state.scope = "file"
	state.source_file = abs_path
	if bufnr and vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
		state.source_buf = bufnr
	else
		local existing = vim.fn.bufnr(abs_path)
		state.source_buf = (existing ~= -1 and vim.api.nvim_buf_is_loaded(existing)) and existing or nil
	end
	state.last_banner = nil
	render.render_header(state, old_sep)
	run_search(state)
end

local function set_multi_file_targets(state, paths, run_search)
	local old_sep = render.get_sep_row(state) or render.sep_row_0(state)
	local tokens = {}
	local seen = {}
	for _, p in ipairs(paths) do
		if p and p ~= "" then
			local tok = parse.format_path_token(p, state.cwd)
			if not seen[tok] then
				seen[tok] = true
				table.insert(tokens, tok)
			end
		end
	end
	if #tokens == 0 then
		vim.notify("No valid file paths selected", vim.log.levels.WARN)
		return
	end
	state.scope = "repo"
	state.paths = table.concat(tokens, " ")
	state.last_banner = nil
	render.render_header(state, old_sep)
	run_search(state)
end

function M.change_target(state, run_search)
	render.read_inputs(state)
	local ok, fzf = pcall(require, "fzf-lua")

	local function pick_repo_file()
		if ok then
			fzf.fzf_exec("rg --files", {
				prompt = "Target Files> ",
				cwd = state.cwd,
				fzf_opts = {
					["--multi"] = true,
					["--header"] = ":: <tab> to select multiple",
				},
				preview = "bat --style=numbers --color=always --line-range=:100 {1} 2>/dev/null || cat {1} 2>/dev/null",
				actions = {
					["default"] = function(selected)
						if not selected or #selected == 0 then
							return
						end
						if #selected == 1 then
							local rel = selected[1]
							local abs = vim.startswith(rel, "/") and vim.fs.normalize(rel)
								or vim.fs.normalize(state.cwd .. "/" .. rel)
							set_file_target(state, abs, nil, run_search)
						else
							local paths = {}
							for _, rel in ipairs(selected) do
								local abs = vim.startswith(rel, "/") and vim.fs.normalize(rel)
									or vim.fs.normalize(state.cwd .. "/" .. rel)
								table.insert(paths, abs)
							end
							set_multi_file_targets(state, paths, run_search)
						end
					end,
				},
			})
		else
			local path = vim.fn.input("Target file: ", "", "file")
			if path and path ~= "" then
				local abs = vim.startswith(path, "/") and vim.fs.normalize(path)
					or vim.fs.normalize(state.cwd .. "/" .. path)
				set_file_target(state, abs, nil, run_search)
			end
		end
	end

	local function pick_open_buffer()
		local items = {}
		local by_label = {}
		for _, b in ipairs(vim.api.nvim_list_bufs()) do
			if b ~= state.buf and vim.api.nvim_buf_is_valid(b) and vim.bo[b].buflisted then
				local name = vim.api.nvim_buf_get_name(b)
				local label = string.format("%d: %s", b, parse.short_display_path(name, state.cwd))
				table.insert(items, label)
				by_label[label] = { buf = b, path = name }
			end
		end
		if #items == 0 then
			vim.notify("No other open buffers", vim.log.levels.INFO)
			return
		end
		if ok then
			fzf.fzf_exec(items, {
				prompt = "Target Buffers> ",
				fzf_opts = {
					["--multi"] = true,
					["--header"] = ":: <tab> to select multiple",
				},
				winopts = { height = 0.35, width = 0.6 },
				actions = {
					["default"] = function(selected)
						if not selected or #selected == 0 then
							return
						end
						if #selected == 1 then
							local entry = by_label[selected[1]]
							if entry then
								set_file_target(state, entry.path, entry.buf, run_search)
							end
						else
							local paths = {}
							for _, label in ipairs(selected) do
								local entry = by_label[label]
								if entry and entry.path ~= "" then
									table.insert(paths, entry.path)
								end
							end
							set_multi_file_targets(state, paths, run_search)
						end
					end,
				},
			})
		else
			vim.ui.select(items, { prompt = "Target Buffer:" }, function(choice)
				local entry = choice and by_label[choice]
				if entry then
					set_file_target(state, entry.path, entry.buf, run_search)
				end
			end)
		end
	end

	local choices = {
		"Current File",
		"Whole Repo",
		"Pick File...",
		"Open Buffers...",
	}

	local function handle_choice(pick)
		if pick == "Current File" then
			if state.scope ~= "file" then
				M.toggle_scope(state, run_search)
			end
		elseif pick == "Whole Repo" then
			local old_sep = render.get_sep_row(state) or render.sep_row_0(state)
			state.scope = "repo"
			state.paths = ""
			maybe_prefill_filetype(state)
			state.last_banner = nil
			render.render_header(state, old_sep)
			run_search(state)
		elseif pick == "Pick File..." then
			pick_repo_file()
		elseif pick == "Open Buffers..." then
			pick_open_buffer()
		end
	end

	if ok and #vim.api.nvim_list_uis() > 0 then
		fzf.fzf_exec(choices, {
			prompt = "Change Target> ",
			winopts = { height = 0.22, width = 0.45, row = 0.4 },
			fzf_opts = { ["--no-info"] = true },
			actions = {
				["default"] = function(selected)
					if selected and selected[1] then
						handle_choice(selected[1])
					end
				end,
			},
		})
	else
		vim.ui.select(choices, { prompt = "Change Target:" }, function(pick)
			if pick then
				handle_choice(pick)
			end
		end)
	end
end

function M.move_field(state, delta, insert_mode)
	local rows = render.input_rows(state)
	if not insert_mode then
		table.insert(rows, render.target_row(state))
	end
	local cur_row = vim.api.nvim_win_get_cursor(0)[1]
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
