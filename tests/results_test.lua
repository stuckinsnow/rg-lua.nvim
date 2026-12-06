local results = require("rg-lua.results")
local ui = require("rg-lua.ui")
local rg_lua = require("rg-lua")

local function press_cr()
	for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, "n")) do
		if m.lhs == "<CR>" then
			m.callback()
			return
		end
	end
	error("<CR> keymap not found")
end

return {
	{
		name = "create_interactive_output maps grouped lines and excludes Found N files header",
		fn = function()
			local sample = table.concat({
				"./lua/rg-lua/init.lua:9:function M.setup(opts)",
				"./lua/rg-lua/init.lua:24:function M.search()",
			}, "\n")
			local files = { "./lua/rg-lua/init.lua" }
			local lines, targets = results.create_interactive_output(sample, files, { "function" }, "All")

			assert(targets[1] == nil, "Header must not map to jump target")
			assert(targets[5] == nil, "Found N files header must not map to jump target")
			assert(targets[6] == nil, "File list under Found N files must not map to jump target")

			local found_l24 = false
			for i, l in ipairs(lines) do
				if l:match("^24:") then
					assert(targets[i] and targets[i].file == "./lua/rg-lua/init.lua" and targets[i].lnum == 24)
					found_l24 = true
				end
			end
			assert(found_l24, "Expected target mapping for line 24")
		end,
	},
	{
		name = "results buffer <CR> opens fzf-lua on Found N files and jumps on grouped match lines",
		fn = function()
			vim.cmd("syntax on")
			vim.api.nvim_set_hl(0, "RgResultsMatch", { fg = "#ffffff" })

			local fzf_calls = 0
			local prev_fzf = package.loaded["fzf-lua"]
			package.loaded["fzf-lua"] = {
				fzf_exec = function()
					fzf_calls = fzf_calls + 1
				end,
			}

			local sample = "./lua/rg-lua/init.lua:24:function M.search()\n"
			local files = { "./lua/rg-lua/init.lua" }
			local lines, targets = results.create_interactive_output(sample, files, { "search" }, "All")

			rg_lua.config.use_main_buffer = false
			local orig_win = vim.api.nvim_get_current_win()
			ui.show_results_buffer(lines, files, { "search" }, targets)
			local res_win = vim.api.nvim_get_current_win()

			-- <CR> on "Found 1 files:" triggers fzf-lua
			vim.api.nvim_win_set_cursor(res_win, { 5, 0 })
			press_cr()
			assert(fzf_calls == 1, "Expected fzf-lua on Found N files")

			-- <CR> on grouped match line jumps in orig_win and keeps side window open
			local match_row = nil
			for i, l in ipairs(lines) do
				if l:match("^24:") then
					match_row = i
					break
				end
			end
			vim.api.nvim_win_set_cursor(res_win, { match_row, 0 })
			press_cr()
			assert(vim.api.nvim_get_current_win() == orig_win)
			assert(vim.api.nvim_win_is_valid(res_win))
			assert(vim.api.nvim_buf_get_name(0):match("lua/rg%-lua/init%.lua$"))
			assert(vim.api.nvim_win_get_cursor(0)[1] == 24)

			vim.api.nvim_win_close(res_win, true)
			package.loaded["fzf-lua"] = prev_fzf
		end,
	},
}
