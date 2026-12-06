local M = {}
local replace = require("rg-lua.replace")

function M.search_files(opts)
	return replace.open_search(opts)
end

function M.search_current_file(opts)
	return replace.open_search_file(opts)
end

function M.search_files_prompt(opts)
	return replace.open_files(opts)
end

function M.setup()
	vim.api.nvim_create_user_command("RgSearch", function(cmd_opts)
		local opts = { mode = "search", scope = "repo" }
		if cmd_opts.bang then
			opts.prefill_filetype = true
		end
		if cmd_opts.args and cmd_opts.args ~= "" then
			opts.search = cmd_opts.args
		elseif cmd_opts.range > 0 then
			local sel = replace.get_visual_selection()
			if sel then
				opts.search = sel
				opts.fixed_strings = true
			end
		end
		M.search_files(opts)
	end, {
		bang = true,
		range = true,
		nargs = "*",
		desc = "Search across the repo in the interactive panel (! prefills current filetype)",
	})

	vim.api.nvim_create_user_command("RgSearchFile", function(cmd_opts)
		local opts = { mode = "search", scope = "file" }
		if cmd_opts.args and cmd_opts.args ~= "" then
			opts.search = cmd_opts.args
		elseif cmd_opts.range > 0 then
			local sel = replace.get_visual_selection()
			if sel then
				opts.search = sel
				opts.fixed_strings = true
			end
		end
		M.search_current_file(opts)
	end, {
		range = true,
		nargs = "*",
		desc = "Search in the current file in the interactive panel",
	})

	vim.api.nvim_create_user_command("RgFiles", function(cmd_opts)
		local opts = { mode = "files", scope = "repo" }
		if cmd_opts.bang then
			opts.prefill_filetype = true
		end
		if cmd_opts.args and cmd_opts.args ~= "" then
			opts.search = cmd_opts.args
		elseif cmd_opts.range > 0 then
			local sel = replace.get_visual_selection()
			if sel then
				opts.search = sel
			end
		end
		M.search_files_prompt(opts)
	end, {
		bang = true,
		range = true,
		nargs = "*",
		desc = "Find files containing terms (AND/OR) in the interactive panel (! prefills current filetype)",
	})
end

return M
