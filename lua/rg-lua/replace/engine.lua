local M = {}

local apply = require("rg-lua.replace.apply")
local parse = require("rg-lua.replace.parse")

local FIELD_SEP = "\031" -- ASCII Unit Separator, safe against colons in paths/lines

M.split_args = parse.split_args
M.parse_flags_info = parse.parse_flags_info

local function is_word_char(byte)
	if not byte then
		return false
	end
	return (byte >= 48 and byte <= 57) -- 0-9
		or (byte >= 65 and byte <= 90) -- A-Z
		or (byte >= 97 and byte <= 122) -- a-z
		or byte == 95 -- _
end

--- Compute individual byte-offset submatches for a list of literal terms on a line.
--- Used for line-level AND queries so each matched term is highlighted individually instead of the whole line.
---@param line_text string
---@param terms string[]
---@param ignore_case boolean
---@param word_only boolean
---@return table[]
function M.find_term_submatches(line_text, terms, ignore_case, word_only)
	local haystack = ignore_case and line_text:lower() or line_text
	local use_exact_len = (#haystack == #line_text)
	local spans = {}

	for _, term in ipairs(terms) do
		if term ~= "" then
			local needle = ignore_case and term:lower() or term
			local init = 1
			while init <= #haystack do
				local s, e = haystack:find(needle, init, true)
				if not s then
					break
				end
				local ok = true
				if word_only then
					local prev_b = s > 1 and haystack:byte(s - 1) or nil
					local next_b = e < #haystack and haystack:byte(e + 1) or nil
					if is_word_char(prev_b) or is_word_char(next_b) then
						ok = false
					end
				end
				if ok and (use_exact_len or e <= #line_text) then
					table.insert(spans, {
						start = s - 1,
						["end"] = e,
						text = line_text:sub(s, e),
					})
				end
				init = s + 1
			end
		end
	end

	table.sort(spans, function(a, b)
		if a.start ~= b.start then
			return a.start < b.start
		end
		return a["end"] > b["end"]
	end)

	local merged = {}
	for _, sp in ipairs(spans) do
		local last = merged[#merged]
		if not last then
			table.insert(merged, sp)
		elseif sp.start < last["end"] then
			if sp["end"] > last["end"] then
				last["end"] = sp["end"]
				last.text = line_text:sub(last.start + 1, last["end"])
			end
		else
			table.insert(merged, sp)
		end
	end

	return merged
end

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
---@param extra table|nil
---@return table
local function parse_json_results(stdout, opts, extra)
	extra = extra or {}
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
			if extra.and_terms and #extra.and_terms > 0 then
				submatches = M.find_term_submatches(text, extra.and_terms, extra.ignore_case, extra.word_only)
			end
			if #submatches == 0 and type(data.submatches) == "table" then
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

local function empty_results()
	return {
		files = {},
		file_map = {},
		total_matches = 0,
		total_lines = 0,
		total_files = 0,
	}
end

--- Check whether all terms appear somewhere across a file group's matched lines.
---@param file_group table
---@param terms string[]
---@param ignore_case boolean
---@param word_only boolean
---@return boolean
local function file_group_has_all_terms(file_group, terms, ignore_case, word_only)
	for _, term in ipairs(terms) do
		local found = false
		for _, m in ipairs(file_group.matches) do
			if #M.find_term_submatches(m.text, { term }, ignore_case, word_only) > 0 then
				found = true
				break
			end
		end
		if not found then
			return false
		end
	end
	return true
end

--- Run file-level AND search across the repo: find files containing ALL terms anywhere in the file,
--- then gather match counts and first-match coordinates for those files.
local function run_files_and_search(opts, terms, sys_opts, active_jobs, is_cancelled, callback)
	local base_info = parse.parse_flags_info(opts.flags)
	local ignore_case = parse.effective_ignore_case(opts.search, base_info)
	local force_case = ignore_case and "ignore" or "sensitive"

	local list_opts = vim.tbl_extend("force", opts, {
		unique = false,
		force_case_mode = force_case,
	})
	local list_flags = parse.build_common_flags(list_opts)
	local target_paths = parse.parse_paths(opts.paths)

	local remaining = #terms
	local term_files = {}
	local term_sets = {}
	local failed = false

	for idx, term in ipairs(terms) do
		local cmd = { "rg", "--files-with-matches", "--color=never" }
		vim.list_extend(cmd, list_flags)
		table.insert(cmd, "--")
		table.insert(cmd, parse.escape_regex(term))
		if #target_paths > 0 then
			vim.list_extend(cmd, target_paths)
		else
			table.insert(cmd, ".")
		end

		local job = vim.system(cmd, sys_opts, function(result)
			if is_cancelled() or failed then
				return
			end
			if result.code == 2 then
				failed = true
				local err_msg = (result.stderr or "ripgrep error"):gsub("^%s+", ""):gsub("%s+$", "")
				vim.schedule(function()
					if not is_cancelled() then
						callback(nil, err_msg)
					end
				end)
				return
			end

			local ordered = {}
			local set = {}
			if result.code == 0 and result.stdout then
				for line in result.stdout:gmatch("[^\r\n]+") do
					if line ~= "" and not set[line] then
						set[line] = true
						table.insert(ordered, line)
					end
				end
			end
			term_files[idx] = ordered
			term_sets[idx] = set
			remaining = remaining - 1

			if remaining > 0 then
				return
			end

			local intersected = {}
			for _, fpath in ipairs(term_files[1] or {}) do
				local in_all = true
				for j = 2, #terms do
					if not (term_sets[j] and term_sets[j][fpath]) then
						in_all = false
						break
					end
				end
				if in_all then
					table.insert(intersected, fpath)
				end
			end

			if #intersected == 0 then
				vim.schedule(function()
					if not is_cancelled() then
						callback(empty_results(), nil)
					end
				end)
				return
			end

			-- Gather match counts and first-match positions for intersected files
			local detail_limit = 250
			local detail_paths = {}
			for i = 1, math.min(#intersected, detail_limit) do
				table.insert(detail_paths, intersected[i])
			end

			local or_parts = {}
			for _, t in ipairs(terms) do
				table.insert(or_parts, parse.escape_regex(t))
			end
			local or_pattern = table.concat(or_parts, "|")

			local detail_opts = vim.tbl_extend("force", opts, {
				files_filter = "",
				glob = "",
				force_case_mode = force_case,
			})
			local detail_flags = parse.build_common_flags(detail_opts)
			local json_cmd = { "rg", "--json" }
			vim.list_extend(json_cmd, detail_flags)
			table.insert(json_cmd, "--")
			table.insert(json_cmd, or_pattern)
			vim.list_extend(json_cmd, detail_paths)

			local detail_job = vim.system(json_cmd, sys_opts, function(det_res)
				if is_cancelled() then
					return
				end
				local parsed = parse_json_results(det_res.stdout or "", opts)
				-- Append any intersected files beyond detail_limit so every matching file is listed
				for i = detail_limit + 1, #intersected do
					local fpath = intersected[i]
					if not parsed.file_map[fpath] then
						local group = {
							path = fpath,
							matches = {},
							match_count = 0,
						}
						parsed.file_map[fpath] = group
						table.insert(parsed.files, group)
						parsed.total_files = parsed.total_files + 1
					end
				end
				vim.schedule(function()
					if not is_cancelled() then
						callback(parsed, nil)
					end
				end)
			end)
			table.insert(active_jobs, detail_job)
		end)
		table.insert(active_jobs, job)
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

	local pattern, terms, needs_pcre = parse.build_query_pattern(opts.search, opts.query_mode)
	if pattern == "" then
		vim.schedule(function()
			if not cancelled then
				callback(empty_results(), nil)
			end
		end)
		return handle
	end

	local sys_opts = { text = true }
	if opts.cwd and opts.cwd ~= "" then
		sys_opts.cwd = opts.cwd
	end

	-- File-level AND in "files" mode: match files containing ALL terms anywhere in the file
	if opts.mode == "files" and opts.query_mode == "and" and #terms >= 2 and opts.scope ~= "file" then
		run_files_and_search(opts, terms, sys_opts, active_jobs, function()
			return cancelled
		end, callback)
		return handle
	end

	local common, flag_info = parse.build_common_flags(opts)
	local target_paths = opts.scope ~= "file" and parse.parse_paths(opts.paths) or {}
	local json_cmd = { "rg", "--json" }

	local use_file_scope_and = (opts.mode == "files" and opts.query_mode == "and" and #terms >= 2 and opts.scope == "file")
	local effective_pattern = pattern
	if use_file_scope_and then
		local or_parts = {}
		for _, t in ipairs(terms) do
			table.insert(or_parts, parse.escape_regex(t))
		end
		effective_pattern = table.concat(or_parts, "|")
	elseif needs_pcre then
		table.insert(json_cmd, "-P")
	end

	vim.list_extend(json_cmd, common)
	table.insert(json_cmd, "--")
	table.insert(json_cmd, effective_pattern)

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

	local ignore_case = parse.effective_ignore_case(opts.search, flag_info)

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

		local parse_extra = nil
		if needs_pcre and not use_file_scope_and then
			parse_extra = {
				and_terms = terms,
				ignore_case = ignore_case,
				word_only = flag_info.word,
			}
		end

		local parsed = parse_json_results(result.stdout or "", opts, parse_extra)

		if use_file_scope_and and #parsed.files > 0 then
			if not file_group_has_all_terms(parsed.files[1], terms, ignore_case, flag_info.word) then
				parsed = empty_results()
			end
		end

		local allow_replace_preview = (opts.mode == nil or opts.mode == "replace") and opts.query_mode ~= "and"
		if
			parsed.total_matches == 0
			or not allow_replace_preview
			or not M.uses_capture_groups(opts.replace, flag_info.fixed_strings)
		then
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
		table.insert(rep_cmd, effective_pattern)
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

M.execute_replacements = apply.execute_replacements

return M
