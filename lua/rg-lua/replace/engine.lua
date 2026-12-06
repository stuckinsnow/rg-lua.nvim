local M = {}

local parse = require("rg-lua.replace.parse")

local FIELD_SEP = "\031" -- ASCII Unit Separator, safe against colons in paths/lines

M.split_args = parse.split_args
M.parse_flags_info = parse.parse_flags_info

--- Check whether a replacement string uses ripgrep capture references ($1, ${name}, $0, etc.)
---@param replace_text string
---@param fixed_strings boolean
---@return boolean
function M.uses_capture_groups(replace_text, fixed_strings)
	if fixed_strings or not replace_text or replace_text == "" then
		return false
	end
	return replace_text:find("%$") ~= nil
end

--- Compute literal replacement for a single line using submatch byte offsets.
---@param line_text string
---@param submatches table[]
---@param replace_text string
---@return string replaced_line, table[] new_spans
function M.apply_literal_submatches(line_text, submatches, replace_text)
	local parts = {}
	local new_spans = {}
	local pos = 0 -- 0-based byte offset
	local new_pos = 0

	for _, sm in ipairs(submatches) do
		local before = line_text:sub(pos + 1, sm.start)
		table.insert(parts, before)
		new_pos = new_pos + #before

		table.insert(parts, replace_text)
		table.insert(new_spans, {
			start = new_pos,
			["end"] = new_pos + #replace_text,
		})
		new_pos = new_pos + #replace_text
		pos = sm["end"]
	end

	table.insert(parts, line_text:sub(pos + 1))
	return table.concat(parts), new_spans
end

--- Compute approximate changed spans when ripgrep --replace produced the replaced line
--- (used when regex capture groups like $1 are present).
---@param orig_line string
---@param new_line string
---@return table[]
local function compute_diff_spans(orig_line, new_line)
	if orig_line == new_line then
		return {}
	end
	local orig_len = #orig_line
	local new_len = #new_line
	local prefix = 0
	while prefix < orig_len and prefix < new_len and orig_line:byte(prefix + 1) == new_line:byte(prefix + 1) do
		prefix = prefix + 1
	end
	local suffix = 0
	while
		suffix < (orig_len - prefix)
		and suffix < (new_len - prefix)
		and orig_line:byte(orig_len - suffix) == new_line:byte(new_len - suffix)
	do
		suffix = suffix + 1
	end
	local span_end = new_len - suffix
	if span_end > prefix then
		return { { start = prefix, ["end"] = span_end } }
	end
	return {}
end

--- Parse ripgrep --json stdout into grouped file match structures.
---@param stdout string
---@param opts table
---@return table
local function parse_json_results(stdout, opts)
	local file_map = {}
	local file_order = {}
	local total_matches = 0
	local total_lines = 0

	local default_file_label = opts.file_label or "[Current Buffer]"

	for line in stdout:gmatch("[^\r\n]+") do
		local ok, decoded = pcall(vim.json.decode, line)
		if ok and decoded and decoded.type == "match" and decoded.data then
			local data = decoded.data
			local raw_path = data.path and data.path.text or nil
			local file_path
			if opts.scope == "file" then
				file_path = opts.file_path or default_file_label
			else
				file_path = raw_path or default_file_label
			end

			local text = (data.lines and data.lines.text or ""):gsub("\r?\n$", "")

			local submatches = {}
			if type(data.submatches) == "table" then
				for _, sm in ipairs(data.submatches) do
					if type(sm.start) == "number" and type(sm["end"]) == "number" then
						table.insert(submatches, {
							start = sm.start,
							["end"] = sm["end"],
							text = sm.match and sm.match.text or "",
						})
					end
				end
			end

			table.sort(submatches, function(a, b)
				return a.start < b.start
			end)

			if not file_map[file_path] then
				file_map[file_path] = {
					path = file_path,
					matches = {},
					match_count = 0,
				}
				table.insert(file_order, file_path)
			end

			local replaced_line, new_spans = M.apply_literal_submatches(text, submatches, opts.replace or "")
			table.insert(file_map[file_path].matches, {
				file = file_path,
				lnum = data.line_number,
				text = text,
				submatches = submatches,
				replaced = replaced_line,
				new_spans = new_spans,
			})
			file_map[file_path].match_count = file_map[file_path].match_count + #submatches
			total_matches = total_matches + #submatches
			total_lines = total_lines + 1
		end
	end

	local files = {}
	for _, path in ipairs(file_order) do
		table.insert(files, file_map[path])
	end

	return {
		files = files,
		file_map = file_map,
		total_matches = total_matches,
		total_lines = total_lines,
		total_files = #files,
	}
end

--- Parse ripgrep --replace output to fill in capture-group replacements.
---@param stdout string
---@param parsed table
---@param opts table
local function apply_rg_replace_output(stdout, parsed, opts)
	local default_file_label = opts.file_label or "[Current Buffer]"
	local lookup = {}
	for _, f in ipairs(parsed.files) do
		lookup[f.path] = {}
		for _, m in ipairs(f.matches) do
			lookup[f.path][m.lnum] = m
		end
	end

	for line in stdout:gmatch("[^\r\n]+") do
		if opts.scope == "file" and opts.stdin ~= nil then
			local lnum_str, content = line:match("^(%d+)" .. FIELD_SEP .. "(.*)$")
			if lnum_str then
				local lnum = tonumber(lnum_str)
				local target_path = opts.file_path or default_file_label
				local m = lookup[target_path] and lookup[target_path][lnum]
				if m then
					m.replaced = content
					m.new_spans = compute_diff_spans(m.text, content)
				end
			end
		else
			local path, lnum_str, content =
				line:match("^([^" .. FIELD_SEP .. "]+)" .. FIELD_SEP .. "(%d+)" .. FIELD_SEP .. "(.*)$")
			if path and lnum_str then
				local lnum = tonumber(lnum_str)
				local target_path = opts.scope == "file" and (opts.file_path or path) or path
				local m = lookup[target_path] and lookup[target_path][lnum]
				if m then
					m.replaced = content
					m.new_spans = compute_diff_spans(m.text, content)
				end
			end
		end
	end
end

--- Run an async search (and optional capture-group preview) using ripgrep.
--- Returns a handle with :cancel().
---@param opts table
---@param callback fun(res: table|nil, err: string|nil)
---@return table handle
function M.search(opts, callback)
	local cancelled = false
	local active_jobs = {}

	local handle = {
		cancel = function()
			cancelled = true
			for _, job in ipairs(active_jobs) do
				pcall(function()
					job:kill(9)
				end)
			end
			active_jobs = {}
		end,
	}

	if not opts.search or opts.search == "" then
		vim.schedule(function()
			if not cancelled then
				callback({
					files = {},
					file_map = {},
					total_matches = 0,
					total_lines = 0,
					total_files = 0,
				}, nil)
			end
		end)
		return handle
	end

	local common, flag_info = parse.build_common_flags(opts)
	local target_paths = opts.scope ~= "file" and parse.parse_paths(opts.paths) or {}
	local json_cmd = { "rg", "--json" }
	vim.list_extend(json_cmd, common)
	table.insert(json_cmd, "--")
	table.insert(json_cmd, opts.search)

	local sys_opts = { text = true }
	if opts.cwd and opts.cwd ~= "" then
		sys_opts.cwd = opts.cwd
	end

	if opts.scope == "file" then
		if opts.stdin ~= nil then
			sys_opts.stdin = opts.stdin
		elseif opts.file_path and opts.file_path ~= "" then
			table.insert(json_cmd, opts.file_path)
		end
	elseif #target_paths > 0 then
		vim.list_extend(json_cmd, target_paths)
	else
		table.insert(json_cmd, ".")
	end

	local job = vim.system(json_cmd, sys_opts, function(result)
		if cancelled then
			return
		end

		if result.code == 2 then
			local err_msg = (result.stderr or "ripgrep error"):gsub("^%s+", ""):gsub("%s+$", "")
			vim.schedule(function()
				if not cancelled then
					callback(nil, err_msg)
				end
			end)
			return
		end

		local parsed = parse_json_results(result.stdout or "", opts)

		if parsed.total_matches == 0 or not M.uses_capture_groups(opts.replace, flag_info.fixed_strings) then
			vim.schedule(function()
				if not cancelled then
					callback(parsed, nil)
				end
			end)
			return
		end

		local rep_cmd = {
			"rg",
			"--no-heading",
			"--line-number",
			"--color=never",
			"--field-match-separator=" .. FIELD_SEP,
			"--replace",
			opts.replace,
		}
		if opts.scope == "file" and opts.stdin ~= nil then
			table.insert(rep_cmd, "--no-filename")
		else
			table.insert(rep_cmd, "--with-filename")
		end
		vim.list_extend(rep_cmd, common)
		table.insert(rep_cmd, "--")
		table.insert(rep_cmd, opts.search)
		if opts.scope == "file" then
			if opts.stdin == nil and opts.file_path and opts.file_path ~= "" then
				table.insert(rep_cmd, opts.file_path)
			end
		elseif #target_paths > 0 then
			vim.list_extend(rep_cmd, target_paths)
		else
			table.insert(rep_cmd, ".")
		end

		local rep_job = vim.system(rep_cmd, sys_opts, function(rep_result)
			if cancelled then
				return
			end
			if rep_result.code == 0 and rep_result.stdout then
				apply_rg_replace_output(rep_result.stdout, parsed, opts)
			end
			vim.schedule(function()
				if not cancelled then
					callback(parsed, nil)
				end
			end)
		end)
		table.insert(active_jobs, rep_job)
	end)

	table.insert(active_jobs, job)
	return handle
end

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
