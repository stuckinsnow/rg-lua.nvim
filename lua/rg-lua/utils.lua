local M = {}

-- Helper function to safely close existing buffer by name
function M.close_existing_buffer(name_pattern)
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(buf) then
			local buf_name = vim.api.nvim_buf_get_name(buf)
			if buf_name:find(name_pattern, 1, true) then
				-- Close any windows showing this buffer first
				for _, win in ipairs(vim.api.nvim_list_wins()) do
					if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
						vim.api.nvim_win_close(win, true)
					end
				end
				-- Delete the buffer if still valid (e.g. not already wiped by bufhidden=wipe)
				if vim.api.nvim_buf_is_valid(buf) then
					vim.api.nvim_buf_delete(buf, { force = true })
				end
			end
		end
	end
end

-- Helper to create side buffer with common setup
function M.create_side_buffer(prefix, width_percent, filetype)
	-- Get config from main module if width_percent not provided
	if not width_percent then
		local rg_lua = require("rg-lua")
		width_percent = rg_lua.config.width_percent or 0.5
	end
	filetype = filetype or "markdown"

	M.close_existing_buffer(prefix)

	local source_win = vim.api.nvim_get_current_win()

	vim.cmd("rightbelow vertical split")
	local win = vim.api.nvim_get_current_win()
	local width = math.floor(vim.o.columns * width_percent)
	vim.api.nvim_win_set_width(win, width)

	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buf, prefix)
	vim.bo[buf].filetype = filetype
	vim.api.nvim_win_set_buf(win, buf)

	vim.wo[win].signcolumn = "no"
	vim.wo[win].wrap = true

	return win, buf, source_win
end

-- Helper to create main buffer (replaces current buffer)
function M.create_main_buffer(prefix, filetype)
	filetype = filetype or "markdown"

	M.close_existing_buffer(prefix)

	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buf, prefix)
	vim.bo[buf].filetype = filetype
	vim.api.nvim_win_set_buf(win, buf)

	vim.wo[win].signcolumn = "no"
	vim.wo[win].wrap = true

	return win, buf
end

-- Unified buffer creation function
function M.create_results_buffer(prefix, filetype)
	local rg_lua = require("rg-lua")

	if rg_lua.config.use_main_buffer then
		return M.create_main_buffer(prefix, filetype)
	else
		return M.create_side_buffer(prefix, nil, filetype)
	end
end

-- Create a vertically-stacked two-window panel (pinned top form + scrollable bottom results)
function M.create_split_panel(form_name, results_name, filetype)
	M.close_existing_buffer(results_name)
	M.close_existing_buffer(form_name)

	local form_win, form_buf, source_win = M.create_results_buffer(form_name, filetype)

	vim.api.nvim_set_current_win(form_win)
	vim.cmd("belowright split")
	local results_win = vim.api.nvim_get_current_win()
	local results_buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(results_buf, results_name)
	vim.bo[results_buf].filetype = filetype or "rg-replace"
	vim.api.nvim_win_set_buf(results_win, results_buf)

	vim.api.nvim_set_current_win(form_win)
	return form_win, form_buf, results_win, results_buf, source_win
end

return M
