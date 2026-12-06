local M = {}

local actions = require("rg-lua.replace.actions")
local parse = require("rg-lua.replace.parse")
local render = require("rg-lua.replace.render")

-- Overridable hooks (for testing / non-fzf fallback)
M._confirm = function(msg, choices, default)
	return actions._confirm(msg, choices, default)
end

M._input = function(prompt, default)
	return actions._input(prompt, default)
end

M._has_ui = function()
	return #vim.api.nvim_list_uis() > 0
end

local function set_file_target(state, abs_path, bufnr, run_search)
	state.scope = "file"
	state.source_file = abs_path
	if bufnr and vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
		state.source_buf = bufnr
	else
		local existing = vim.fn.bufnr(abs_path)
		state.source_buf = (existing ~= -1 and vim.api.nvim_buf_is_loaded(existing)) and existing or nil
	end
	state.last_banner = nil
	render.render_header(state)
	run_search(state)
end

local function set_multi_file_targets(state, paths, run_search)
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
	render.render_header(state)
	run_search(state)
end

--- Change the panel target (Current File, Whole Repo, Pick File..., Open Buffers...).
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
			if b ~= state.buf and b ~= state.results_buf and vim.api.nvim_buf_is_valid(b) and vim.bo[b].buflisted then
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
				actions.toggle_scope(state, run_search)
			end
		elseif pick == "Whole Repo" then
			state.scope = "repo"
			state.paths = ""
			actions.maybe_prefill_filetype(state)
			state.last_banner = nil
			render.render_header(state)
			run_search(state)
		elseif pick == "Pick File..." then
			pick_repo_file()
		elseif pick == "Open Buffers..." then
			pick_open_buffer()
		end
	end

	if ok and M._has_ui() then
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

--- Open matching files from current results in fzf-lua (multi-select with preview) or vim.ui.select.
function M.pick_result_files(state)
	local res = state.results
	if not res or res.total_files == 0 then
		vim.notify("No matching files to pick", vim.log.levels.INFO)
		return
	end

	local items = {}
	local by_label = {}
	for _, fg in ipairs(res.files) do
		local display = parse.short_display_path(fg.path, state.cwd)
		local first = fg.matches and fg.matches[1]
		table.insert(items, display)
		by_label[display] = {
			path = fg.path,
			lnum = first and first.lnum or 1,
			col = first and first.submatches and first.submatches[1] and first.submatches[1].start or 0,
		}
	end

	local ok, fzf = pcall(require, "fzf-lua")
	if ok and M._has_ui() then
		local mode_tag = parse.format_query_mode_label(state.query_mode, parse.parse_flags_info(state.flags).fixed_strings)
		fzf.fzf_exec(items, {
			prompt = string.format('Files [%s] "%s"> ', mode_tag, state.search or ""),
			cwd = state.cwd,
			preview = "bat --style=numbers --color=always --line-range=:200 {1} 2>/dev/null || cat {1} 2>/dev/null || echo '[File not readable]'",
			fzf_opts = {
				["--multi"] = true,
				["--preview-window"] = "right:50%:wrap",
				["--bind"] = "ctrl-/:toggle-preview,tab:down,shift-tab:up,ctrl-a:select-all,ctrl-d:deselect-all,ctrl-t:toggle",
				["--cycle"] = true,
				["--header"] = ":: <ctrl-t> mark · <ctrl-a> all · <CR> open",
			},
			actions = {
				["default"] = function(selected)
					if not selected or #selected == 0 then
						return
					end
					local entries = {}
					for _, label in ipairs(selected) do
						local entry = by_label[label]
						if entry then
							table.insert(entries, entry)
						end
					end
					actions.open_files(state, entries)
				end,
			},
		})
		return
	end

	vim.ui.select(items, { prompt = "Open Matching File:" }, function(choice)
		local entry = choice and by_label[choice]
		if entry then
			actions.open_files(state, { entry })
		end
	end)
end

--- Toggle mark on file under cursor in Files mode.
function M.toggle_mark_file(state)
	if state.mode ~= "files" or not state.results_win or not vim.api.nvim_win_is_valid(state.results_win) then
		return
	end
	local row = vim.api.nvim_win_get_cursor(state.results_win)[1]
	local target = state.line_targets[row]
	if not target or target.kind ~= "file" then
		return
	end
	state.marked_files = state.marked_files or {}
	if state.marked_files[target.file] then
		state.marked_files[target.file] = nil
	else
		state.marked_files[target.file] = true
	end
	vim.api.nvim_win_call(state.results_win, function()
		local view = vim.fn.winsaveview()
		render.render_results(state)
		vim.fn.winrestview(view)
	end)
end

--- Open all marked files (or all matching files if none marked) into buffers.
function M.open_marked_or_all_files(state)
	local res = state.results
	if not res or res.total_files == 0 then
		vim.notify("No matching files to open", vim.log.levels.INFO)
		return
	end

	local marked = state.marked_files or {}
	local entries = {}
	local using_marks = false
	for _, fg in ipairs(res.files) do
		if marked[fg.path] then
			using_marks = true
			local first = fg.matches and fg.matches[1]
			table.insert(entries, {
				path = fg.path,
				lnum = first and first.lnum or 1,
				col = first and first.submatches and first.submatches[1] and first.submatches[1].start or 0,
			})
		end
	end

	if not using_marks then
		for _, fg in ipairs(res.files) do
			local first = fg.matches and fg.matches[1]
			table.insert(entries, {
				path = fg.path,
				lnum = first and first.lnum or 1,
				col = first and first.submatches and first.submatches[1] and first.submatches[1].start or 0,
			})
		end
		if #entries > 10 then
			local choice = M._confirm(string.format("Open all %d matching files into buffers?", #entries), "&Yes\n&No", 2)
			if choice ~= 1 then
				return
			end
		end
	end

	actions.open_files(state, entries)
end

--- Format current results as plain text lines for saving to disk.
function M.format_results_for_save(state)
	local res = state.results
	local lines = {}
	local flag_info = parse.parse_flags_info(state.flags)
	local mode_name = state.mode == "files" and "Files" or (state.mode == "search" and "Search" or "Search & Replace")
	local q_label = parse.format_query_mode_label(state.query_mode, flag_info.fixed_strings)
	if state.unique and state.mode ~= "files" then
		q_label = q_label .. " (Unique)"
	end

	table.insert(lines, "Search: " .. (state.search or ""))
	table.insert(lines, "Mode: " .. mode_name .. " [" .. q_label .. "]")
	table.insert(lines, "Date: " .. os.date("%Y-%m-%d %H:%M:%S"))
	table.insert(lines, "")

	local files = res and res.files or {}
	table.insert(lines, string.format("Found %d files:", #files))
	for _, fg in ipairs(files) do
		table.insert(lines, parse.short_display_path(fg.path, state.cwd))
	end

	if state.mode ~= "files" then
		table.insert(lines, "")
		for _, fg in ipairs(files) do
			table.insert(lines, parse.short_display_path(fg.path, state.cwd))
			for _, m in ipairs(fg.matches or {}) do
				table.insert(lines, string.format("%d:%s", m.lnum, m.text))
			end
			table.insert(lines, "")
		end
	end

	return lines
end

--- Prompt for a filename and save the current results to disk.
function M.save_results(state)
	if not state.results or state.results.total_files == 0 then
		vim.notify("No results to save", vim.log.levels.INFO)
		return
	end
	local default_name = "search_results_" .. os.date("%Y%m%d_%H%M%S") .. ".txt"
	local filename = M._input("Save to file: ", default_name)
	if not filename or filename == "" then
		return
	end
	local file, err = io.open(filename, "w")
	if not file then
		vim.notify("Failed to save file: " .. tostring(err), vim.log.levels.ERROR)
		return
	end
	local lines = M.format_results_for_save(state)
	for _, line in ipairs(lines) do
		file:write(line .. "\n")
	end
	file:close()
	vim.notify("Results saved to " .. filename, vim.log.levels.INFO)
end

return M
