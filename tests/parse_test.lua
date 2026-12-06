local parse = require("rg-lua.replace.parse")

return {
	{
		name = "split_args handles spaces and quotes",
		fn = function()
			local toks = parse.split_args('-i -g "*.lua" \'my dir/file.lua\' plain')
			assert(vim.deep_equal(toks, { "-i", "-g", "*.lua", "my dir/file.lua", "plain" }))
			assert(vim.deep_equal(parse.split_args("   "), {}))
		end,
	},
	{
		name = "parse_flags_info detects case, fixed, word, hidden, and combined flags",
		fn = function()
			local smart = parse.parse_flags_info("")
			assert(smart.case_mode == "smart" and not smart.fixed_strings and not smart.hidden)

			local combined = parse.parse_flags_info("-iFw --hidden")
			assert(combined.case_mode == "ignore")
			assert(combined.fixed_strings == true)
			assert(combined.word == true)
			assert(combined.hidden == true)

			local sensitive = parse.parse_flags_info("-i -s")
			assert(sensitive.case_mode == "sensitive")
		end,
	},
	{
		name = "update_flag_tokens adds and removes cleanly",
		fn = function()
			local f = parse.update_flag_tokens("-w -i", "-s", { "-i", "--ignore-case", "-s" })
			assert(f == "-w -s", "got: " .. f)
			local cleared = parse.update_flag_tokens(f, nil, { "-s" })
			assert(cleared == "-w", "got: " .. cleared)
		end,
	},
	{
		name = "parse_files_filter handles filetypes, negated filetypes, dot extensions, and globs",
		fn = function()
			local args = parse.parse_files_filter("lua, !md, .tsx, !.css, *.js, !*test*, Makefile")
			assert(
				vim.deep_equal(
					args,
					{ "-t", "lua", "-T", "md", "-g", "*.tsx", "-g", "!*.css", "-g", "*.js", "-g", "!*test*", "-g", "Makefile" }
				),
				"unexpected args: " .. vim.inspect(args)
			)
		end,
	},
	{
		name = "parse_paths splits and preserves quoted paths",
		fn = function()
			local paths = parse.parse_paths('lua/rg-lua "dir with spaces/a.lua"')
			assert(vim.deep_equal(paths, { "lua/rg-lua", "dir with spaces/a.lua" }))
		end,
	},
	{
		name = "short_display_path and format_path_token",
		fn = function()
			assert(parse.short_display_path("/repo/lua/a.lua", "/repo") == "lua/a.lua")
			assert(parse.format_path_token("/repo/dir with space/a.lua", "/repo") == '"dir with space/a.lua"')
		end,
	},
	{
		name = "escape_regex and build_query_pattern handle OR, AND, quotes, and hyphens",
		fn = function()
			assert(parse.escape_regex("rg-lua.v1") == "rg-lua\\.v1")
			assert(parse.escape_regex("a+b(c)[d]") == "a\\+b\\(c\\)\\[d\\]")

			local pat_or, terms_or, pcre_or = parse.build_query_pattern('rg-lua "hello world"', "or")
			assert(pat_or == "rg-lua|hello world", "got: " .. pat_or)
			assert(vim.deep_equal(terms_or, { "rg-lua", "hello world" }))
			assert(pcre_or == false)

			local pat_and, terms_and, pcre_and = parse.build_query_pattern("alpha beta.x", "and")
			assert(pat_and == "^(?=.*alpha)(?=.*beta\\.x).*$", "got: " .. pat_and)
			assert(vim.deep_equal(terms_and, { "alpha", "beta.x" }))
			assert(pcre_and == true)

			-- Single term in AND mode does not need PCRE2
			local single_pat, single_terms, single_pcre = parse.build_query_pattern("only", "and")
			assert(single_pat == "only" and #single_terms == 1 and single_pcre == false)
		end,
	},
	{
		name = "build_common_flags strips -F in OR/AND modes and applies --max-count=1 for unique",
		fn = function()
			local flags, info = parse.build_common_flags({
				flags = "-iF -w",
				query_mode = "or",
				unique = true,
				scope = "repo",
			})
			assert(info.fixed_strings == false)
			assert(vim.tbl_contains(flags, "-i"))
			assert(vim.tbl_contains(flags, "-w"))
			assert(vim.tbl_contains(flags, "--max-count=1"))
			assert(not vim.tbl_contains(flags, "-F") and not vim.tbl_contains(flags, "--fixed-strings"))
		end,
	},
}
