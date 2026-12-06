local M = {}

local actions = require("rg-lua.replace.actions")
local engine = require("rg-lua.replace.engine")
local keymaps = require("rg-lua.replace.keymaps")
local parse = require("rg-lua.replace.parse")
local pickers = require("rg-lua.replace.pickers")
local render = require("rg-lua.replace.render")
local utils = require("rg-lua.utils")

local BUFFER_NAME = "rg-replace"
local RESULTS_BUFFER_NAME = "rg-replace-results"
local DEBOUNCE_MS = 120

-- Overridable hooks (for testing / non-fzf fallback)
M._confirm = function(msg, choices, default)
	return vim.fn.confirm(msg, choices, default)
end

M._input = function(prompt, default)
	return vim.fn.input(prompt, default or "")
end

M._has_ui = function()
	return #vim.api.nvim_list_uis() > 0
end

actions._confirm = function(msg, choices, default)
	return M._confirm(msg, choices, default)
end

actions._input = function(prompt, default)
	return M._input(prompt, default)
end

pickers._confirm = function(msg, choices, default)
	return M._confirm(msg, choices, default)
end

pickers._input = function(prompt, default)
	return M._input(prompt, default)
end

pickers._has_ui = function()
	return M._has_ui()
end

-- Active singleton state (one replace side panel at a time)
local active_state = nil

local function cancel_pending(state)
	if state.debounce_timer then
		state.debounce_timer:stop()
		state.debounce_timer:close()
		state.debounce_timer = nil
	end
	if state.active_search then
		state.active_search.cancel()
		state.active_search = nil
	end
end

local function run_search(state)
	cancel_pending(state)
	if not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end

	state.last_error = nil

	if state.search == "" then
		state.is_searching = false
		state.results = nil
		render.render_input_decorations(state)
		render.render_results(state)
		return
	end

	local stdin_content = nil
	if state.scope == "file" then
		if
			state.source_buf
			and vim.api.nvim_buf_is_valid(state.source_buf)
			and vim.api.nvim_buf_is_loaded(state.source_buf)
		then
			local buf_lines = vim.api.nvim_buf_get_lines(state.source_buf, 0, -1, false)
			stdin_content = table.concat(buf_lines, "\n") .. "\n"
		elseif not state.source_file or state.source_file == "" then
			state.is_searching = false
			state.last_error = "No target file available"
			render.render_results(state)
			return
		end
	end

	state.is_searching = true
	render.render_results(state)

	state.search_seq = (state.search_seq or 0) + 1
	local seq = state.search_seq

	state.active_search = engine.search({
		mode = state.mode,
		query_mode = state.query_mode,
		unique = state.unique and state.mode ~= "files",
		search = state.search,
		replace = state.replace,
		files_filter = state.files_filter,
		paths = state.paths,
		flags = state.flags,
		scope = state.scope,
		file_path = state.source_file,
		file_label = parse.short_display_path(state.source_file, state.cwd),
		stdin = stdin_content,
		cwd = state.cwd,
	}, function(res, err)
		if not vim.api.nvim_buf_is_valid(state.buf) or seq ~= state.search_seq then
			return
		end
		state.is_searching = false
		state.active_search = nil
		state.last_error = err
		state.results = res
		if state.marked_files then
			local kept = {}
			if res and res.file_map then
				for path, v in pairs(state.marked_files) do
					if v and res.file_map[path] then
						kept[path] = true
					end
				end
			end
			state.marked_files = kept
		end
		render.render_results(state)
	end)
end

local function schedule_search(state)
	if state.debounce_timer then
		state.debounce_timer:stop()
		state.debounce_timer:close()
		state.debounce_timer = nil
	end
	local timer = vim.uv.new_timer()
	state.debounce_timer = timer
	timer:start(
		DEBOUNCE_MS,
		0,
		vim.schedule_wrap(function()
			if state.debounce_timer == timer then
				timer:stop()
				timer:close()
				state.debounce_timer = nil
			end
			if vim.api.nvim_buf_is_valid(state.buf) then
				run_search(state)
			end
		end)
	)
end

local function close_panel(state)
	if not state or state.is_closing then
		return
	end
	state.is_closing = true
	cancel_pending(state)
	local rg_lua = require("rg-lua")
	local buf = state.buf
	local win = state.win
	local res_buf = state.results_buf
	local res_win = state.results_win

	if active_state == state then
		active_state = nil
	end

	-- Always close the bottom results split first
	if res_win and vim.api.nvim_win_is_valid(res_win) then
		pcall(vim.api.nvim_win_close, res_win, true)
	end
	if res_buf and vim.api.nvim_buf_is_valid(res_buf) then
		pcall(vim.api.nvim_buf_delete, res_buf, { force = true })
	end

	if rg_lua.config.use_main_buffer then
		if win and vim.api.nvim_win_is_valid(win) then
			if state.source_buf and vim.api.nvim_buf_is_valid(state.source_buf) and state.source_buf ~= buf then
				vim.api.nvim_win_set_buf(win, state.source_buf)
			else
				local alt_buf = vim.fn.bufnr("#")
				if alt_buf ~= -1 and vim.api.nvim_buf_is_valid(alt_buf) and alt_buf ~= buf then
					vim.api.nvim_win_set_buf(win, alt_buf)
				else
					local new_buf = vim.api.nvim_create_buf(true, false)
					vim.api.nvim_win_set_buf(win, new_buf)
				end
			end
		end
		if buf and vim.api.nvim_buf_is_valid(buf) then
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
		end
	else
		if win and vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		if buf and vim.api.nvim_buf_is_valid(buf) then
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
		end
		if actions.is_normal_window(state.source_win) then
			pcall(vim.api.nvim_set_current_win, state.source_win)
		end
	end
end

local function apply_panel_win_opts(state)
	if state.is_closing then
		return
	end
	if state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == state.buf then
		vim.wo[state.win].number = false
		vim.wo[state.win].relativenumber = false
		vim.wo[state.win].statuscolumn = ""
		vim.wo[state.win].signcolumn = "yes:1"
		vim.wo[state.win].foldcolumn = "0"
		vim.wo[state.win].scrolloff = 0
		vim.wo[state.win].cursorline = true
		vim.wo[state.win].wrap = false
		vim.wo[state.win].spell = false
		vim.wo[state.win].winfixheight = true
	end
	if
		state.results_win
		and vim.api.nvim_win_is_valid(state.results_win)
		and vim.api.nvim_win_get_buf(state.results_win) == state.results_buf
	then
		vim.wo[state.results_win].number = false
		vim.wo[state.results_win].relativenumber = false
		vim.wo[state.results_win].statuscolumn = ""
		vim.wo[state.results_win].signcolumn = "yes:1"
		vim.wo[state.results_win].foldcolumn = "0"
		vim.wo[state.results_win].scrolloff = 2
		vim.wo[state.results_win].cursorline = true
		vim.wo[state.results_win].wrap = false
		vim.wo[state.results_win].spell = false
	end
end

local function setup_autocmds(state)
	local buf = state.buf
	local group = vim.api.nvim_create_augroup("RgLuaReplace_" .. buf, { clear = true })

	-- While typing in Insert mode: only update placeholders; defer searching until Normal mode
	vim.api.nvim_create_autocmd("TextChangedI", {
		group = group,
		buffer = buf,
		callback = function()
			if state.is_rendering or vim.api.nvim_buf_get_changedtick(buf) == state.last_render_tick then
				return
			end
			local prev = render.snapshot_inputs(state)
			render.read_inputs(state)
			if not render.inputs_changed(state, prev) then
				return
			end
			state.dirty = true
			state.last_banner = nil
			render.render_input_decorations(state)
		end,
	})

	-- Trigger search immediately upon returning to Normal mode
	vim.api.nvim_create_autocmd("InsertLeave", {
		group = group,
		buffer = buf,
		callback = function()
			if state.is_rendering then
				return
			end
			local prev = render.snapshot_inputs(state)
			render.read_inputs(state)
			if not state.dirty and not render.inputs_changed(state, prev) then
				return
			end
			local flags_changed = state.flags ~= prev.flags or state.dirty
			state.dirty = false
			state.last_banner = nil
			if flags_changed then
				render.render_header(state)
			else
				render.render_input_decorations(state)
			end
			run_search(state)
		end,
	})

	-- Normal-mode edits (p, dd, x, u, etc.) trigger search
	vim.api.nvim_create_autocmd("TextChanged", {
		group = group,
		buffer = buf,
		callback = function()
			if state.is_rendering or vim.api.nvim_buf_get_changedtick(buf) == state.last_render_tick then
				return
			end
			local prev = render.snapshot_inputs(state)
			render.read_inputs(state)
			if not state.dirty and not render.inputs_changed(state, prev) then
				return
			end
			local flags_changed = state.flags ~= prev.flags
			state.dirty = false
			state.last_banner = nil
			if flags_changed then
				render.render_header(state)
			else
				render.render_input_decorations(state)
			end
			schedule_search(state)
		end,
	})

	vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
		group = group,
		buffer = buf,
		callback = function()
			if not state.is_rendering then
				render.sync_modifiable(state)
			end
		end,
	})

	vim.api.nvim_create_autocmd("WinResized", {
		group = group,
		callback = function()
			if state.is_closing or not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(state.win) then
				return
			end
			if render.get_win_width(state.win) == state.last_width then
				return
			end
			render.render_header(state)
			render.render_results(state)
		end,
	})

	-- Keep panel window options clean against global statuscolumn / number WinEnter/WinLeave autocmds
	local panel_bufs = { buf }
	if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
		table.insert(panel_bufs, state.results_buf)
	end
	for _, pbuf in ipairs(panel_bufs) do
		vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "WinLeave" }, {
			group = group,
			buffer = pbuf,
			callback = function()
				apply_panel_win_opts(state)
				vim.schedule(function()
					apply_panel_win_opts(state)
				end)
			end,
		})
	end

	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			pcall(vim.api.nvim_del_augroup_by_id, group)
			if not state.is_closing then
				vim.schedule(function()
					close_panel(state)
				end)
			end
		end,
	})

	if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
		-- Keep panel window options clean against global statuscolumn / number WinEnter/WinLeave autocmds
	local panel_bufs = { buf }
	if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
		table.insert(panel_bufs, state.results_buf)
	end
	for _, pbuf in ipairs(panel_bufs) do
		vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "WinLeave" }, {
			group = group,
			buffer = pbuf,
			callback = function()
				apply_panel_win_opts(state)
				vim.schedule(function()
					apply_panel_win_opts(state)
				end)
			end,
		})
	end

	vim.api.nvim_create_autocmd("BufWipeout", {
			group = group,
			buffer = state.results_buf,
			callback = function()
				pcall(vim.api.nvim_del_augroup_by_id, group)
				if not state.is_closing then
					vim.schedule(function()
						close_panel(state)
					end)
				end
			end,
		})
	end
end

--- Open (or reopen) the Search & Replace side panel.
---@param opts table|nil
---@return table state
function M.open(opts)
	opts = opts or {}
	render.setup_highlights()

	local cur_win = vim.api.nvim_get_current_win()
	local cur_buf = vim.api.nvim_get_current_buf()

	local source_buf = cur_buf
	local source_file = vim.api.nvim_buf_get_name(cur_buf)
	local source_win = cur_win

	if active_state and (cur_buf == active_state.buf or cur_buf == active_state.results_buf) then
		source_buf = active_state.source_buf
		source_file = active_state.source_file
		source_win = active_state.source_win
	end

	if active_state then
		close_panel(active_state)
	end

	local win, buf, results_win, results_buf, created_source_win =
		utils.create_split_panel(BUFFER_NAME, RESULTS_BUFFER_NAME, "rg-replace")
	if created_source_win and created_source_win ~= win and created_source_win ~= results_win then
		source_win = created_source_win
	end

	for _, b in ipairs({ buf, results_buf }) do
		vim.bo[b].buftype = "nofile"
		vim.bo[b].bufhidden = "wipe"
		vim.bo[b].swapfile = false
		vim.bo[b].buflisted = false
		vim.b[b].completion = false
	end

	local rg_lua = require("rg-lua")
	local mode = opts.mode
	if mode ~= "search" and mode ~= "files" and mode ~= "replace" then
		mode = "replace"
	end
	local scope = opts.scope == "file" and "file" or "repo"
	local query_mode = opts.query_mode
	if query_mode ~= "pattern" and query_mode ~= "or" and query_mode ~= "and" then
		if mode == "files" and not opts.fixed_strings then
			query_mode = "and"
		else
			query_mode = "pattern"
		end
	end
	local unique = opts.unique == true
	local initial_search = opts.search or ""
	local initial_replace = opts.replace or ""
	local initial_files_filter = opts.files_filter or opts.glob or ""
	if initial_files_filter == "" then
		if opts.filetype and opts.filetype ~= "" then
			local ft = opts.filetype
			if ft:match("^%.[^/%.]+$") then
				initial_files_filter = "*" .. ft
			elseif ft:find("[%*%?%[%{/%.]") then
				initial_files_filter = ft
			else
				initial_files_filter = "*." .. ft
			end
		else
			local prefill_ft = opts.prefill_filetype
			if prefill_ft == nil then
				if mode == "replace" then
					prefill_ft = rg_lua.config.prefill_filetype
				else
					prefill_ft = false
				end
			end
			if prefill_ft and source_buf and vim.api.nvim_buf_is_valid(source_buf) and vim.bo[source_buf].buftype == "" then
				local ext = vim.fn.fnamemodify(source_file or "", ":e")
				if ext ~= "" then
					initial_files_filter = "*." .. ext
				end
			end
		end
	end
	local initial_paths = opts.paths or ""

	local initial_flags = opts.flags or ""
	if opts.fixed_strings then
		initial_flags = parse.update_flag_tokens(initial_flags, "-F", { "-F", "--fixed-strings" })
	end
	if opts.case_mode == "ignore" then
		initial_flags = parse.update_flag_tokens(initial_flags, "-i", { "-i", "--ignore-case", "-s", "--case-sensitive" })
	elseif opts.case_mode == "sensitive" then
		initial_flags = parse.update_flag_tokens(initial_flags, "-s", { "-i", "--ignore-case", "-s", "--case-sensitive" })
	end
	if opts.hidden then
		initial_flags = parse.update_flag_tokens(initial_flags, "--hidden", { "--hidden" })
	end

	local state = {
		win = win,
		buf = buf,
		results_win = results_win,
		results_buf = results_buf,
		source_win = source_win,
		source_buf = source_buf,
		source_file = source_file,
		cwd = vim.fn.getcwd(),
		mode = mode,
		query_mode = query_mode,
		unique = unique,
		scope = scope,
		search = initial_search,
		replace = initial_replace,
		files_filter = initial_files_filter,
		paths = initial_paths,
		flags = initial_flags,
		results = nil,
		marked_files = {},
		line_targets = {},
		cached_header_hls = {},
		is_searching = false,
		is_rendering = false,
		is_closing = false,
		dirty = false,
		last_error = nil,
		last_banner = nil,
		last_render_tick = nil,
		last_width = nil,
		search_seq = 0,
		debounce_timer = nil,
		active_search = nil,
	}

	active_state = state

	apply_panel_win_opts(state)
	render.render_header(state)
	render.render_results(state)
	keymaps.setup(state, {
		run_search = run_search,
		close_panel = close_panel,
	})
	setup_autocmds(state)

	local should_start_insert = opts.start_insert
	if initial_search ~= "" then
		if mode == "replace" then
			vim.api.nvim_win_set_cursor(win, { render.ROW_REPLACE, #initial_replace })
		else
			vim.api.nvim_win_set_cursor(win, { render.ROW_SEARCH, #initial_search })
			if should_start_insert == nil then
				should_start_insert = false
			end
		end
		run_search(state)
	else
		vim.api.nvim_win_set_cursor(win, { render.ROW_SEARCH, 0 })
	end

	vim.fn.winrestview({ topline = 1 })
	render.sync_modifiable(state)

	if should_start_insert ~= false and #vim.api.nvim_list_uis() > 0 then
		vim.cmd("startinsert!")
	end

	return state
end

function M.close()
	if active_state then
		close_panel(active_state)
	end
end

function M.get_state()
	return active_state
end

return M
