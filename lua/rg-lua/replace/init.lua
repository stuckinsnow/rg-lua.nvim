local M = {}

local ui = require("rg-lua.replace.ui")

--- Extract single-line visual selection text if command was invoked with a visual range.
---@return string|nil
function M.get_visual_selection()
	local start_pos = vim.fn.getpos("'<")
	local end_pos = vim.fn.getpos("'>")
	local start_line, start_col = start_pos[2], start_pos[3]
	local end_line, end_col = end_pos[2], end_pos[3]

	if start_line == 0 or end_line == 0 or start_line ~= end_line then
		return nil
	end

	local line = vim.api.nvim_buf_get_lines(0, start_line - 1, start_line, false)[1]
	if not line or line == "" then
		return nil
	end

	if start_col > end_col then
		start_col, end_col = end_col, start_col
	end

	local selected = line:sub(start_col, end_col)
	if selected == "" then
		return nil
	end
	return selected
end

--- Open Search & Replace side window (whole repo by default).
---@param opts table|nil
function M.open(opts)
	opts = vim.tbl_extend("force", { mode = "replace", scope = "repo" }, opts or {})
	return ui.open(opts)
end

--- Open Search & Replace side window scoped to the current file.
---@param opts table|nil
function M.open_file(opts)
	opts = vim.tbl_extend("force", { mode = "replace" }, opts or {}, { scope = "file" })
	return ui.open(opts)
end

--- Open unified side window directly in Search mode.
---@param opts table|nil
function M.open_search(opts)
	opts = vim.tbl_extend("force", { mode = "search", scope = "repo" }, opts or {})
	return ui.open(opts)
end

--- Open unified side window in Search mode scoped to the current file.
---@param opts table|nil
function M.open_search_file(opts)
	opts = vim.tbl_extend("force", { mode = "search" }, opts or {}, { scope = "file" })
	return ui.open(opts)
end

--- Open unified side window directly in Files mode (AND/OR multi-term file discovery).
---@param opts table|nil
function M.open_files(opts)
	opts = vim.tbl_extend("force", { mode = "files", scope = "repo" }, opts or {})
	return ui.open(opts)
end

function M.close()
	ui.close()
end

function M.setup()
	vim.api.nvim_create_user_command("RgReplace", function(cmd_opts)
		local opts = { mode = "replace", scope = "repo" }
		if cmd_opts.bang then
			opts.prefill_filetype = true
		end
		if cmd_opts.args and cmd_opts.args ~= "" then
			opts.search = cmd_opts.args
		elseif cmd_opts.range > 0 then
			local sel = M.get_visual_selection()
			if sel then
				opts.search = sel
				opts.fixed_strings = true
			end
		end
		M.open(opts)
	end, {
		bang = true,
		range = true,
		nargs = "*",
		desc = "Search and replace across the whole repo (! prefills current filetype)",
	})

	vim.api.nvim_create_user_command("RgReplaceFile", function(cmd_opts)
		local opts = { mode = "replace", scope = "file" }
		if cmd_opts.args and cmd_opts.args ~= "" then
			opts.search = cmd_opts.args
		elseif cmd_opts.range > 0 then
			local sel = M.get_visual_selection()
			if sel then
				opts.search = sel
				opts.fixed_strings = true
			end
		end
		M.open_file(opts)
	end, {
		range = true,
		nargs = "*",
		desc = "Search and replace in the current file",
	})
end

return M
