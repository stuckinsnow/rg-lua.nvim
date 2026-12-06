local M = {}

local cached_rg_types = nil

--- Lazily query ripgrep's built-in file types (lua, ts, py, rust, etc.) once.
---@return table<string, boolean>
local function get_rg_types()
	if cached_rg_types then
		return cached_rg_types
	end
	cached_rg_types = {}
	local res = vim.system({ "rg", "--type-list" }, { text = true }):wait()
	if res and res.code == 0 and res.stdout then
		for line in res.stdout:gmatch("[^\r\n]+") do
			local name = line:match("^([^:%s]+):")
			if name then
				cached_rg_types[name] = true
			end
		end
	end
	return cached_rg_types
end

--- Split a shell-like argument string respecting single and double quotes.
---@param str string|nil
---@return string[]
function M.split_args(str)
	local tokens = {}
	if not str or str:match("^%s*$") then
		return tokens
	end
	local i = 1
	local len = #str
	while i <= len do
		while i <= len and str:sub(i, i):match("%s") do
			i = i + 1
		end
		if i > len then
			break
		end
		local buf = {}
		local quote = nil
		while i <= len do
			local ch = str:sub(i, i)
			if quote then
				if ch == quote then
					quote = nil
				elseif ch == "\\" and quote == '"' and i < len then
					i = i + 1
					table.insert(buf, str:sub(i, i))
				else
					table.insert(buf, ch)
				end
			else
				if ch:match("%s") then
					break
				elseif ch == '"' or ch == "'" then
					quote = ch
				else
					table.insert(buf, ch)
				end
			end
			i = i + 1
		end
		local tok = table.concat(buf)
		if tok ~= "" then
			table.insert(tokens, tok)
		end
	end
	return tokens
end

--- Inspect raw flags text to determine effective UI states (fixed, case, hidden, word, no_ignore).
---@param flags_text string|nil
---@return table
function M.parse_flags_info(flags_text)
	local info = {
		fixed_strings = false,
		case_mode = "smart", -- "smart" | "ignore" | "sensitive"
		has_explicit_case = false,
		hidden = false,
		word = false,
		no_ignore = false,
	}
	for _, tok in ipairs(M.split_args(flags_text)) do
		if tok == "-F" or tok == "--fixed-strings" then
			info.fixed_strings = true
		elseif tok == "--no-fixed-strings" then
			info.fixed_strings = false
		elseif tok == "-i" or tok == "--ignore-case" then
			info.case_mode = "ignore"
			info.has_explicit_case = true
		elseif tok == "-s" or tok == "--case-sensitive" then
			info.case_mode = "sensitive"
			info.has_explicit_case = true
		elseif tok == "-S" or tok == "--smart-case" then
			info.case_mode = "smart"
			info.has_explicit_case = true
		elseif tok == "--hidden" or tok == "-." then
			info.hidden = true
		elseif tok == "--no-hidden" then
			info.hidden = false
		elseif tok == "-w" or tok == "--word-regexp" then
			info.word = true
		elseif tok == "-u" or tok == "-uu" or tok == "-uuu" or tok == "--no-ignore" then
			info.no_ignore = true
		elseif tok:match("^%-[a-zA-Z]+$") then
			if tok:find("F", 2, true) then
				info.fixed_strings = true
			end
			if tok:find("i", 2, true) then
				info.case_mode = "ignore"
				info.has_explicit_case = true
			elseif tok:find("s", 2, true) then
				info.case_mode = "sensitive"
				info.has_explicit_case = true
			elseif tok:find("S", 2, true) then
				info.case_mode = "smart"
				info.has_explicit_case = true
			end
			if tok:find("w", 2, true) then
				info.word = true
			end
			if tok:find("u", 2, true) then
				info.no_ignore = true
			end
		end
	end
	return info
end

--- Add and/or remove specific flag tokens cleanly in a flags string.
---@param flags_str string|nil
---@param add_token string|nil
---@param remove_tokens string[]|nil
---@return string
function M.update_flag_tokens(flags_str, add_token, remove_tokens)
	local remove_set = {}
	for _, t in ipairs(remove_tokens or {}) do
		remove_set[t] = true
	end
	local kept = {}
	for _, tok in ipairs(M.split_args(flags_str)) do
		if not remove_set[tok] then
			table.insert(kept, tok)
		end
	end
	if add_token and add_token ~= "" then
		table.insert(kept, add_token)
	end
	return table.concat(kept, " ")
end

--- Parse Files Filter string (supports filetypes like `lua`, `!json`, `type:ts` AND globs like `*.lua`, `!*test*`).
---@param filter_text string|nil
---@return string[]
function M.parse_files_filter(filter_text)
	local args = {}
	if not filter_text or filter_text:match("^%s*$") then
		return args
	end
	local rg_types = nil
	local raw_tokens = M.split_args(filter_text:gsub(",", " "))
	for _, token in ipairs(raw_tokens) do
		local explicit_type = token:match("^type:(.+)$")
		local neg_explicit_type = token:match("^!type:(.+)$")
		if explicit_type then
			table.insert(args, "-t")
			table.insert(args, explicit_type)
		elseif neg_explicit_type then
			table.insert(args, "-T")
			table.insert(args, neg_explicit_type)
		elseif token:match("^%.[^/%.]+$") then
			-- Shorthand extension like `.tsx` -> `*.tsx`
			table.insert(args, "-g")
			table.insert(args, "*" .. token)
		elseif token:match("^!%.[^/%.]+$") then
			-- Negated shorthand extension like `!.tsx` -> `!*.tsx`
			table.insert(args, "-g")
			table.insert(args, "!*" .. token:sub(2))
		elseif token:find("[%*%?%[%{/%.]") then
			table.insert(args, "-g")
			table.insert(args, token)
		elseif token:sub(1, 1) == "!" then
			local bare = token:sub(2)
			rg_types = rg_types or get_rg_types()
			if rg_types[bare] then
				table.insert(args, "-T")
				table.insert(args, bare)
			else
				table.insert(args, "-g")
				table.insert(args, token)
			end
		else
			rg_types = rg_types or get_rg_types()
			if rg_types[token] then
				table.insert(args, "-t")
				table.insert(args, token)
			else
				table.insert(args, "-g")
				table.insert(args, token)
			end
		end
	end
	return args
end

--- Parse Paths string into path arguments (expanding ~ if present).
---@param paths_text string|nil
---@return string[]
function M.parse_paths(paths_text)
	local paths = {}
	for _, tok in ipairs(M.split_args(paths_text)) do
		if vim.startswith(tok, "~") then
			tok = vim.fn.expand(tok)
		end
		table.insert(paths, tok)
	end
	return paths
end

--- Build base ripgrep flags shared by search and replace preview commands.
---@param opts table
---@return string[], table flag_info
function M.build_common_flags(opts)
	local flags = {}
	local user_flags = M.split_args(opts.flags)
	local info = M.parse_flags_info(opts.flags)

	if not info.has_explicit_case then
		if opts.case_mode == "ignore" then
			table.insert(flags, "--ignore-case")
		elseif opts.case_mode == "sensitive" then
			table.insert(flags, "--case-sensitive")
		else
			table.insert(flags, "--smart-case")
		end
	end

	if opts.fixed_strings and not info.fixed_strings then
		table.insert(flags, "--fixed-strings")
		info.fixed_strings = true
	end

	if opts.hidden and not info.hidden then
		table.insert(flags, "--hidden")
		info.hidden = true
	end

	local has_git_exclude = false
	for _, f in ipairs(user_flags) do
		table.insert(flags, f)
		if f == "!.git" then
			has_git_exclude = true
		end
	end

	if info.hidden and not has_git_exclude then
		table.insert(flags, "--glob")
		table.insert(flags, "!.git")
	end

	if opts.scope ~= "file" then
		local filter = opts.files_filter or opts.glob
		for _, g in ipairs(M.parse_files_filter(filter)) do
			table.insert(flags, g)
		end
	end

	return flags, info
end

---@param path string|nil
---@param cwd string|nil
---@return string
function M.short_display_path(path, cwd)
	if not path or path == "" then
		return "[No Name]"
	end
	local base = cwd and cwd ~= "" and cwd or vim.fn.getcwd()
	local norm_path = vim.fs.normalize(path)
	local norm_base = vim.fs.normalize(base)
	if vim.startswith(norm_path, norm_base .. "/") then
		return norm_path:sub(#norm_base + 2)
	end
	return path:gsub("^%./", "")
end

---@param path string
---@param cwd string|nil
---@return string
function M.format_path_token(path, cwd)
	local display = M.short_display_path(path, cwd)
	if display:find("%s") then
		return '"' .. display:gsub('"', '\\"') .. '"'
	end
	return display
end

---@param case_mode string
---@return string
function M.format_case_label(case_mode)
	if case_mode == "ignore" then
		return "Ignore Case"
	elseif case_mode == "sensitive" then
		return "Case Sensitive"
	end
	return "Smart Case"
end

return M
