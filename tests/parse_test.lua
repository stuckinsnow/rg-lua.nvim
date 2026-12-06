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
}
