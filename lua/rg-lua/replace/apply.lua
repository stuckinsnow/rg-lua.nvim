local M = {}

--- Apply replacements to an open Neovim buffer (preserving undo history).
---@param buf integer
---@param matches table[]
---@param write_if_clean boolean
---@return integer replaced_count, string|nil err
local function replace_in_buffer(buf, matches, write_if_clean)
	if not vim.api.nvim_buf_is_valid(buf) then
		return 0, "Buffer is no longer valid"
	end
	if not vim.bo[buf].modifiable then
		return 0, "Buffer is not modifiable"
	end

	local was_modified = vim.bo[buf].modified
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	local replaced_count = 0

	for _, m in ipairs(matches) do
		local idx = m.lnum
		if idx >= 1 and idx <= #lines and lines[idx] == m.text then
			lines[idx] = m.replaced
			replaced_count = replaced_count + #m.submatches
		end
	end

	if replaced_count > 0 then
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		if write_if_clean and not was_modified and vim.api.nvim_buf_get_name(buf) ~= "" then
			vim.api.nvim_buf_call(buf, function()
				vim.cmd("silent write")
			end)
		end
	end

	return replaced_count, nil
end

--- Apply replacements to a file on disk (preserving CRLF vs LF and trailing newline).
---@param filepath string
---@param matches table[]
---@return integer replaced_count, string|nil err
local function replace_on_disk(filepath, matches)
	local f, open_err = io.open(filepath, "rb")
	if not f then
		return 0, open_err or ("Failed to open " .. filepath)
	end
	local raw = f:read("*a")
	f:close()

	local eol = raw:find("\r\n", 1, true) and "\r\n" or "\n"
	local has_trailing_nl = raw:sub(-1) == "\n"

	local normalized = raw:gsub("\r\n", "\n")
	if has_trailing_nl then
		normalized = normalized:sub(1, -2)
	end

	local lines = vim.split(normalized, "\n", { plain = true })
	local replaced_count = 0

	for _, m in ipairs(matches) do
		local idx = m.lnum
		if idx >= 1 and idx <= #lines and lines[idx] == m.text then
			lines[idx] = m.replaced
			replaced_count = replaced_count + #m.submatches
		end
	end

	if replaced_count == 0 then
		return 0, nil
	end

	local new_content = table.concat(lines, eol)
	if has_trailing_nl then
		new_content = new_content .. eol
	end

	local wf, write_err = io.open(filepath, "wb")
	if not wf then
		return 0, write_err or ("Failed to write " .. filepath)
	end
	wf:write(new_content)
	wf:close()

	return replaced_count, nil
end

---@param path string
---@param cwd string|nil
---@return string
local function resolve_path(path, cwd)
	if vim.startswith(path, "/") then
		return vim.fs.normalize(path)
	end
	local base = cwd and cwd ~= "" and cwd or vim.fn.getcwd()
	local clean = path:gsub("^%./", "")
	return vim.fs.normalize(base .. "/" .. clean)
end

--- Execute replacements across a list of file match groups.
---@param file_groups table[]
---@param opts table { scope = "file"|"repo", source_buf = integer|nil, cwd = string|nil }
---@return table summary { replacements = integer, files = integer, errors = string[] }
function M.execute_replacements(file_groups, opts)
	local total_replacements = 0
	local total_files = 0
	local errors = {}

	for _, group in ipairs(file_groups) do
		local count = 0
		local err = nil

		if opts.scope == "file" and opts.source_buf and vim.api.nvim_buf_is_valid(opts.source_buf) then
			count, err = replace_in_buffer(opts.source_buf, group.matches, false)
		else
			local abs_path = resolve_path(group.path, opts.cwd)
			local bufnr = vim.fn.bufnr(abs_path)
			if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
				count, err = replace_in_buffer(bufnr, group.matches, true)
			else
				count, err = replace_on_disk(abs_path, group.matches)
			end
		end

		if err then
			table.insert(errors, group.path .. ": " .. err)
		elseif count > 0 then
			total_replacements = total_replacements + count
			total_files = total_files + 1
		end
	end

	return {
		replacements = total_replacements,
		files = total_files,
		errors = errors,
	}
end

return M
