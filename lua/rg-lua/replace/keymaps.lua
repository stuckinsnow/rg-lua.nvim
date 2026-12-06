local M = {}

local actions = require("rg-lua.replace.actions")
local parse = require("rg-lua.replace.parse")
local pickers = require("rg-lua.replace.pickers")
local render = require("rg-lua.replace.render")

local function make_mapper(buf)
	return function(mode, lhs, rhs, desc)
		vim.keymap.set(mode, lhs, rhs, {
			buffer = buf,
			nowait = true,
			silent = true,
			desc = desc,
		})
	end
end

local function setup_shared_keymaps(buf, state, callbacks)
	local map = make_mapper(buf)
	local run_search = callbacks.run_search
	local close_panel = callbacks.close_panel

	-- Buffer-local <leader>q closes the panel without affecting <leader>q outside this panel
	map("n", "<leader>q", function()
		close_panel(state)
	end, "Close panel")

	-- Buffer-local <leader>\ group (shows all options in which-key only when in this panel)
	local ok_wk, wk = pcall(require, "which-key")
	if ok_wk and wk.add then
		wk.add({
			{ "<leader>\\", group = "RG Panel", buffer = buf },
		})
	end

	map("n", "<leader>\\m", function()
		actions.cycle_mode(state, run_search)
	end, "Cycle mode (Search / Files / Replace)")

	map("n", "<leader>\\a", function()
		actions.cycle_query_mode(state, run_search)
	end, "Cycle query mode (Pattern / OR / AND)")

	map("n", "<leader>\\u", function()
		actions.toggle_unique(state, run_search)
	end, "Toggle unique files only")

	map("n", "<leader>\\p", function()
		pickers.pick_result_files(state)
	end, "Pick matching files (fzf-lua)")

	map("n", "<leader>\\w", function()
		pickers.save_results(state)
	end, "Save results to file")

	map("n", "<leader>\\r", function()
		if state.mode ~= "replace" then
			actions.set_mode(state, "replace", run_search, { focus_replace = true, start_insert = true })
		else
			actions.trigger_contextual_replace(state, true, run_search)
		end
	end, "Replace all (or switch to Replace mode)")

	map("n", "<leader>\\l", function()
		actions.trigger_contextual_replace(state, false, run_search)
	end, "Replace this line / file")

	map("n", "<leader>\\s", function()
		render.read_inputs(state)
		actions.toggle_scope(state, run_search)
	end, "Toggle scope (file / repo)")

	map("n", "<leader>\\t", function()
		pickers.change_target(state, run_search)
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
		if state.query_mode ~= "pattern" then
			state.query_mode = "pattern"
			if not info.fixed_strings then
				state.flags = parse.update_flag_tokens(state.flags, "-F", { "--no-fixed-strings" })
			end
		elseif info.fixed_strings then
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
	end, "Close panel")
end

local function setup_form_keymaps(state, callbacks)
	local buf = state.buf
	local map = make_mapper(buf)
	local run_search = callbacks.run_search
	local close_panel = callbacks.close_panel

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

	-- Seamless downward navigation from bottom of form into results split
	for _, key in ipairs({ "j", "<Down>" }) do
		vim.keymap.set("n", key, function()
			local row = vim.api.nvim_win_get_cursor(0)[1]
			if row >= render.target_row(state) and state.results_win and vim.api.nvim_win_is_valid(state.results_win) then
				vim.schedule(function()
					actions.focus_results(state, 1)
				end)
				return ""
			end
			return key
		end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Move down (or into results)" })
	end

	-- <CR> on Target row changes target; on input rows searches, jumps to results, or triggers replace
	map("n", "<CR>", function()
		local row = vim.api.nvim_win_get_cursor(0)[1]
		if row == render.target_row(state) then
			pickers.change_target(state, run_search)
			return
		end
		if render.is_input_row(state, row) then
			if state.dirty or not state.results then
				state.dirty = false
				render.read_inputs(state)
				run_search(state)
			elseif state.mode == "replace" then
				actions.trigger_contextual_replace(state, true, run_search)
			else
				actions.focus_results(state)
			end
		end
	end, "Change target, search, jump to results, or replace all")

	-- Keep normal Vim editing keys intact on input lines; allow quick keys on label/header/target rows
	vim.keymap.set("n", "q", function()
		if not render.is_input_row(state, vim.api.nvim_win_get_cursor(0)[1]) then
			vim.schedule(function()
				close_panel(state)
			end)
			return ""
		end
		return "q"
	end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Close panel" })

	vim.keymap.set("n", "s", function()
		if not render.is_input_row(state, vim.api.nvim_win_get_cursor(0)[1]) then
			vim.schedule(function()
				pickers.save_results(state)
			end)
			return ""
		end
		return "s"
	end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Save results to file" })

	vim.keymap.set("n", "p", function()
		if not render.is_input_row(state, vim.api.nvim_win_get_cursor(0)[1]) then
			vim.schedule(function()
				pickers.pick_result_files(state)
			end)
			return ""
		end
		return "p"
	end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Pick matching files (fzf-lua)" })
end

local function setup_results_keymaps(state, callbacks)
	local buf = state.results_buf
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local map = make_mapper(buf)
	local run_search = callbacks.run_search
	local close_panel = callbacks.close_panel

	-- Seamless upward navigation from top of results back into pinned form
	for _, key in ipairs({ "k", "<Up>" }) do
		vim.keymap.set("n", key, function()
			if vim.api.nvim_win_get_cursor(0)[1] <= 1 and state.win and vim.api.nvim_win_is_valid(state.win) then
				vim.schedule(function()
					actions.focus_form(state, render.target_row(state), false)
				end)
				return ""
			end
			return key
		end, { buffer = buf, expr = true, nowait = true, silent = true, desc = "Move up (or into form)" })
	end

	map("n", "<Tab>", function()
		actions.focus_form(state, render.ROW_SEARCH, false)
	end, "Focus Search field")

	map("n", "<S-Tab>", function()
		actions.focus_form(state, render.target_row(state), false)
	end, "Focus Target row")

	map("n", "i", function()
		actions.focus_form(state, render.ROW_SEARCH, true)
	end, "Edit Search field")

	-- <CR> on match/file line jumps to exact location; on any other line opens fzf-lua file picker
	map("n", "<CR>", function()
		local row = vim.api.nvim_win_get_cursor(0)[1]
		local target = state.line_targets[row]
		if target and (target.kind == "file" or target.kind == "match") then
			actions.jump_to_target(state, target)
			return
		end
		if state.results and state.results.total_files > 0 then
			pickers.pick_result_files(state)
		end
	end, "Jump to match/file or open fzf-lua file picker")

	map("n", "q", function()
		close_panel(state)
	end, "Close panel")

	map("n", "s", function()
		pickers.save_results(state)
	end, "Save results to file")

	map("n", "p", function()
		pickers.pick_result_files(state)
	end, "Pick matching files (fzf-lua)")

	map("n", "m", function()
		if state.mode == "files" then
			pickers.toggle_mark_file(state)
		end
	end, "Toggle file mark (Files mode)")

	map("n", "O", function()
		if state.mode == "files" then
			pickers.open_marked_or_all_files(state)
		end
	end, "Open marked or all files (Files mode)")

	map("n", "r", function()
		if state.mode ~= "replace" then
			return
		end
		local row = vim.api.nvim_win_get_cursor(0)[1]
		local target = state.line_targets[row]
		if target and (target.kind == "file" or target.kind == "match") then
			render.read_inputs(state)
			if state.query_mode == "and" then
				vim.notify(
					"AND mode matches whole lines — switch query mode (<leader>\\a) to Pattern or OR to replace",
					vim.log.levels.WARN
				)
				return
			end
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
		end
	end, "Replace just this line or file")

	map("n", "R", function()
		if state.mode == "replace" then
			actions.trigger_contextual_replace(state, true, run_search)
		end
	end, "Replace all matches")
end

--- Register all buffer-local keymaps and which-key group for both panel buffers.
---@param state table
---@param callbacks table { run_search = function, close_panel = function }
function M.setup(state, callbacks)
	setup_shared_keymaps(state.buf, state, callbacks)
	setup_form_keymaps(state, callbacks)
	if state.results_buf and vim.api.nvim_buf_is_valid(state.results_buf) then
		setup_shared_keymaps(state.results_buf, state, callbacks)
		setup_results_keymaps(state, callbacks)
	end
end

return M
