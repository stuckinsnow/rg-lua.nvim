local M = {}

local actions = require("rg-lua.replace.actions")
local engine = require("rg-lua.replace.engine")
local parse = require("rg-lua.replace.parse")
local render = require("rg-lua.replace.render")
local utils = require("rg-lua.utils")

local BUFFER_NAME = "rg-replace"
local DEBOUNCE_MS = 120

-- Overridable confirm hook (for testing / non-fzf fallback)
M._confirm = function(msg, choices, default)
	return vim.fn.confirm(msg, choices, default)
end

actions._confirm = function(msg, choices, default)
	return M._confirm(msg, choices, default)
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
	if not state then
		return
	end
	cancel_pending(state)
	local rg_lua = require("rg-lua")
	local buf = state.buf
	local win = state.win

	if active_state == state then
		active_state = nil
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
			vim.api.nvim_buf_delete(buf, { force = true })
		end
	else
		if win and vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
		if buf and vim.api.nvim_buf_is_valid(buf) then
			vim.api.nvim_buf_delete(buf, { force = true })
		end
		if actions.is_normal_window(state.source_win) then
			vim.api.nvim_set_current_win(state.source_win)
		end
	end
end

local function setup_keymaps(state)
	local buf = state.buf
	local function map(mode, lhs, rhs, desc)
		vim.keymap.set(mode, lhs, rhs, {
			buffer = buf,
			nowait = true,
			silent = true,
			desc = desc,
		})
	end

	-- Buffer-local <leader>q closes the panel without affecting <leader>q outside this buffer
	map("n", "<leader>q", function()
		close_panel(state)
	end, "Close search & replace")

	-- Buffer-local <leader>\ group (shows all options in which-key only when in this window)
	local ok_wk, wk = pcall(require, "which-key")
	if ok_wk and wk.add then
		wk.add({
			{ "<leader>\\", group = "RG Replace", buffer = buf },
		})
	end

	map("n", "<leader>\\r", function()
		actions.trigger_contextual_replace(state, true, run_search)
	end, "Replace all matches")

	map("n", "<leader>\\l", function()
		actions.trigger_contextual_replace(state, false, run_search)
	end, "Replace this line / file")

	map("n", "<leader>\\s", function()
		render.read_inputs(state)
		actions.toggle_scope(state, run_search)
	end, "Toggle scope (file / repo)")

	map("n", "<leader>\\t", function()
		actions.change_target(state, run_search)
	end, "Change target (repo / file / buffer)")

	map("n", "<leader>\\c", function()
		render.read_inputs(state)
		local info = parse.parse_flags_info(state.flags)
		local case_flags = { "-i", "--ignore-case", "-s", "--case-sensitive", "-S", "--smart-case" }
		if info.case_mode == "smart" then
			state.flags = parse.update_flag_tokens(state.flags, "-i", case_flags)
		elseif info.case_mode == "ignore" then
			state.flags = parse.update_flag_tokens(state.flags, "-s", case_flags)
		else
			state.flags = parse.update_flag_tokens(state.flags, nil, case_flags)
		end
		state.last_banner = nil
		render.render_header(state)
		run_search(state)
	end, "Cycle case mode")

	map("n", "<leader>\\f", function()
		render.read_inputs(state)
		local info = parse.parse_flags_info(state.flags)
		if info.fixed_strings then
			state.flags = parse.update_flag_tokens(state.flags, nil, { "-F", "--fixed-strings" })
		else
			state.flags = parse.update_flag_tokens(state.flags, "-F", { "--no-fixed-strings" })
		end
		state.last_banner = nil
		render.render_header(state)
		run_search(state)
	end, "Toggle fixed strings / regex")

	map("n", "<leader>\\h", function()
		render.read_inputs(state)
		local info = parse.parse_flags_info(state.flags)
		if info.hidden then
			state.flags = parse.update_flag_tokens(state.flags, nil, { "--hidden", "-." })
		else
			state.flags = parse.update_flag_tokens(state.flags, "--hidden", { "--no-hidden" })
		end
		state.last_banner = nil
		render.render_header(state)
		run_search(state)
	end, "Toggle hidden files")

	map("n", "<leader>\\q", function()
		close_panel(state)
	end, "Close search & replace")

	-- Field navigation
	map("i", "<CR>", function()
		local rows = render.input_rows(state)
		local cur_row = vim.api.nvim_win_get_cursor(0)[1]
		if cur_row < rows[#rows] then
			actions.move_field(state, 1, true)
		else
			vim.cmd("stopinsert")
		end
	end, "Next input field")

	map("i", "<Tab>", function()
		actions.move_field(state, 1, true)
	end, "Next input field")

	map("i", "<S-Tab>", function()
		actions.move_field(state, -1, true)
	end, "Previous input field")

	map("n", "<Tab>", function()
		actions.move_field(state, 1, false)
	end, "Next input field")

	map("n", "<S-Tab>", function()
		actions.move_field(state, -1, false)
	end, "Previous input field")

	-- <CR> in Normal mode: jump to match, change target on Target row, or replace all on input lines
	map("n", "<CR>", function()
		local row = vim.api.nvim_win_get_cursor(0)[1]
		local target = state.line_targets[row]
		if target then
			actions.jump_to_target(state, target)
			return
		end
		if row == render.target_row(state) then
			actions.change_target(state, run_search)
			return
		end
		if render.is_input_row(state, row) then
			if state.dirty or not state.results then
				state.dirty = false
				render.read_inputs(state)
				run_search(state)
			else
				actions.trigger_contextual_replace(state, true, run_search)
			end
		end
	end, "Jump to match, change target, or replace all")

	-- Results-area convenience keys (keep normal Vim editing keys intact on input lines)
	vim.keymap.set("n", "q", function()
		if not render.is_input_row(state, vim.api.nvim_win_get_cursor(0)[1]) then
			vim.schedule(function()
				close_panel(state)
			end)
			return ""
		end
		return "q"
	end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Close from results area" })

	vim.keymap.set("n", "r", function()
		local row = vim.api.nvim_win_get_cursor(0)[1]
		if render.is_input_row(state, row) then
			return "r"
		end
		local target = state.line_targets[row]
		if target then
			vim.schedule(function()
				render.read_inputs(state)
				if target.kind == "file" and target.file_group then
					local label = parse.short_display_path(target.file, state.cwd)
					actions.confirm_and_replace(state, { target.file_group }, label, run_search)
				elseif target.kind == "match" and target.match then
					local single_group = {
						{
							path = target.file,
							matches = { target.match },
							match_count = #target.match.submatches,
						},
					}
					local label = string.format("%s:%d", parse.short_display_path(target.file, state.cwd), target.lnum)
					actions.confirm_and_replace(state, single_group, label, run_search)
				end
			end)
		end
		return ""
	end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Replace just this line or file" })

	vim.keymap.set("n", "R", function()
		if render.is_input_row(state, vim.api.nvim_win_get_cursor(0)[1]) then
			return "R"
		end
		vim.schedule(function()
			actions.trigger_contextual_replace(state, true, run_search)
		end)
		return ""
	end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Replace all matches (from results)" })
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
			if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(state.win) then
				return
			end
			if render.get_win_width(state.win) == state.last_width then
				return
			end
			render.render_header(state)
			render.render_results(state)
		end,
	})

	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			cancel_pending(state)
			if active_state == state then
				active_state = nil
			end
			pcall(vim.api.nvim_del_augroup_by_id, group)
		end,
	})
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

	if active_state and cur_buf == active_state.buf then
		source_buf = active_state.source_buf
		source_file = active_state.source_file
		source_win = active_state.source_win
	end

	if active_state then
		close_panel(active_state)
	end

	local win, buf, created_source_win = utils.create_results_buffer(BUFFER_NAME, "rg-replace")
	if created_source_win and created_source_win ~= win then
		source_win = created_source_win
	end

	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].buflisted = false
	vim.b[buf].completion = false
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "yes:2"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].scrolloff = 0
	vim.wo[win].cursorline = true
	vim.wo[win].wrap = false
	vim.wo[win].spell = false

	local rg_lua = require("rg-lua")
	local scope = opts.scope == "file" and "file" or "repo"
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
				prefill_ft = rg_lua.config.prefill_filetype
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
		source_win = source_win,
		source_buf = source_buf,
		source_file = source_file,
		cwd = vim.fn.getcwd(),
		scope = scope,
		search = initial_search,
		replace = initial_replace,
		files_filter = initial_files_filter,
		paths = initial_paths,
		flags = initial_flags,
		results = nil,
		line_targets = {},
		cached_header_hls = {},
		is_searching = false,
		is_rendering = false,
		dirty = false,
		last_error = nil,
		last_banner = nil,
		last_render_tick = nil,
		last_width = nil,
		search_seq = 0,
		sep_mark = nil,
		debounce_timer = nil,
		active_search = nil,
	}

	active_state = state

	render.render_header(state, 0)
	render.render_results(state)
	setup_keymaps(state)
	setup_autocmds(state)

	if initial_search ~= "" then
		vim.api.nvim_win_set_cursor(win, { render.ROW_REPLACE, #initial_replace })
		run_search(state)
	else
		vim.api.nvim_win_set_cursor(win, { render.ROW_SEARCH, 0 })
	end

	vim.fn.winrestview({ topline = 1 })
	render.sync_modifiable(state)

	if opts.start_insert ~= false and #vim.api.nvim_list_uis() > 0 then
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
