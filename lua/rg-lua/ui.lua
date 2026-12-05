local M = {}
local utils = require("rg-lua.utils")

function M.get_search_input()
	-- Get search terms
	local search_input = vim.fn.input("Search terms (space-separated): ")
	if not search_input or search_input:match("^%s*$") then
		return nil
	end

	-- Parse search terms
	local search_terms = {}
	for term in search_input:gmatch("%S+") do
		table.insert(search_terms, term)
	end

	if #search_terms == 0 then
		return nil
	end

	return search_terms
end

function M.get_search_mode(search_terms, callback)
	-- Choose search mode based on number of terms
	if #search_terms == 1 then
		-- Single term - only ask about unique
		local options = { "All Results", "Unique Files Only" }
		require("fzf-lua").fzf_exec(options, {
			prompt = "Result mode> ",
			winopts = { height = 0.15 },
			actions = {
				["default"] = function(selected)
					if not selected or #selected == 0 then
						return
					end
					local result_mode = selected[1]
					local search_mode = result_mode == "Unique Files Only" and "Unique" or "All"
					callback(search_mode)
				end,
			},
		})
	else
		-- Multiple terms - ask about AND/OR and unique
		local options = { "OR Search", "AND Search", "Unique OR", "Unique AND" }
		require("fzf-lua").fzf_exec(options, {
			prompt = "Search mode> ",
			winopts = { height = 0.2 },
			actions = {
				["default"] = function(selected)
					if not selected or #selected == 0 then
						return
					end
					local search_mode = selected[1]
					callback(search_mode)
				end,
			},
		})
	end
end

local function is_normal_window(win)
	return win
		and vim.api.nvim_win_is_valid(win)
		and vim.api.nvim_win_get_config(win).relative == ""
end

local function open_target_location(target, results_win, source_win)
	if vim.fn.filereadable(target.file) == 0 then
		vim.notify("File not readable: " .. target.file, vim.log.levels.ERROR)
		return
	end

	local rg_lua = require("rg-lua")
	if not rg_lua.config.use_main_buffer then
		local target_win = nil
		if is_normal_window(source_win) and source_win ~= results_win then
			target_win = source_win
		else
			for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
				if w ~= results_win and is_normal_window(w) then
					target_win = w
					break
				end
			end
		end

		if target_win then
			vim.api.nvim_set_current_win(target_win)
		else
			vim.cmd("leftabove vertical split")
		end
	end

	vim.cmd("edit " .. vim.fn.fnameescape(target.file))

	local line_count = vim.api.nvim_buf_line_count(0)
	local lnum = math.max(1, math.min(target.lnum or 1, line_count))
	vim.api.nvim_win_set_cursor(0, { lnum, 0 })
	vim.cmd("normal! zvzz")
end

function M.show_results_buffer(markdown_lines, files, search_terms, line_targets)
	local win, buf, source_win = utils.create_results_buffer("search_results", "rg-results")
	line_targets = line_targets or {}

	vim.api.nvim_buf_set_lines(buf, 0, -1, false, markdown_lines)
	vim.bo[buf].modifiable = false

	-- Set up custom syntax highlighting
	M.setup_syntax_highlighting(buf)

	-- Add dynamic highlighting for search terms
	M.highlight_search_terms(buf, search_terms)

	-- Rest of your existing keymap code...
	vim.keymap.set("n", "q", function()
		local rg_lua = require("rg-lua")
		if rg_lua.config.use_main_buffer then
			-- For main buffer mode: switch to alternate buffer or create new one
			local alt_buf = vim.fn.bufnr("#")
			if alt_buf ~= -1 and vim.api.nvim_buf_is_valid(alt_buf) and alt_buf ~= buf then
				vim.api.nvim_win_set_buf(win, alt_buf)
			else
				-- No valid alternate buffer, create a new empty one
				local new_buf = vim.api.nvim_create_buf(true, false)
				vim.api.nvim_win_set_buf(win, new_buf)
			end
			-- Clean up the search results buffer
			vim.api.nvim_buf_delete(buf, { force = true })
		else
			-- For side buffer mode: close the window as before
			vim.api.nvim_win_close(win, true)
		end
	end, { buffer = buf, nowait = true, desc = "Close search results" })

	vim.keymap.set("n", "<CR>", function()
		local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
		local target = line_targets[cursor_line]
		if target then
			open_target_location(target, win, source_win)
			return
		end

		if #files == 0 then
			vim.notify("No files to open", vim.log.levels.WARN)
			return
		end

		require("fzf-lua").fzf_exec(files, {
			prompt = "Open File> ",
			fzf_opts = {
				["--header"] = string.format("Files from search: %s", table.concat(search_terms, " ")),
				["--multi"] = true,
			},
			preview = "bat --style=numbers --color=always --line-range=:100 {1} 2>/dev/null || cat {1} 2>/dev/null || echo '[File not readable]'",
			actions = {
				["default"] = function(selected)
					if selected and #selected > 0 then
						vim.cmd("edit " .. vim.fn.fnameescape(selected[1]))
					end
				end,
			},
		})
	end, { buffer = buf, nowait = true, desc = "Jump to match or open file picker" })

	vim.keymap.set("n", "s", function()
		local filename = vim.fn.input("Save to file: ", "search_results_" .. os.date("%Y%m%d_%H%M%S") .. ".txt")
		if filename and filename ~= "" then
			local file = io.open(filename, "w")
			if file then
				for _, line in ipairs(markdown_lines) do
					file:write(line .. "\n")
				end
				file:close()
				vim.notify("Results saved to " .. filename, vim.log.levels.INFO)
			else
				vim.notify("Failed to save file", vim.log.levels.ERROR)
			end
		end
	end, { buffer = buf, nowait = true, desc = "Save to file" })

	local rg_lua = require("rg-lua")
	local buffer_type = rg_lua.config.use_main_buffer and "main buffer" or "side buffer"

	vim.notify(
		string.format(
			"Search results in %s: %d files | <CR>=jump/pick file, s=save to file, q=close",
			buffer_type,
			#files
		),
		vim.log.levels.INFO
	)
end

function M.setup_syntax_highlighting(buf)
	-- Set up syntax matching
	vim.api.nvim_buf_call(buf, function()
		-- Clear any existing syntax
		vim.cmd("syntax clear")

		-- Highlight header lines first
		vim.cmd([[syntax match RgResultsHeader "^Search Terms:.*$"]])
		vim.cmd([[syntax match RgResultsHeader "^Search Mode:.*$"]])
		vim.cmd([[syntax match RgResultsHeader "^Date:.*$"]])
		vim.cmd([[syntax match RgResultsHeader "^Found \d\+ files:$"]])

		-- Highlight file paths (lines that start with ./ and don't contain line numbers)
		vim.cmd([[syntax match RgResultsFile "^\./[^:]*$"]])

		-- Highlight files in the file list section
		vim.cmd([[syntax match RgResultsFileList "^\./.*" contained]])

		-- Highlight normal content text (lines that start with line numbers)
		vim.cmd([[syntax match RgResultsContent "^\d\+:.*$"]])
	end)
end

function M.highlight_search_terms(buf, search_terms)
	vim.api.nvim_buf_call(buf, function()
		-- Clear existing content highlighting
		vim.cmd([[syntax clear RgResultsContent]])
		vim.cmd([[syntax clear RgResultsMatch]])

		-- Define search term matches (all use same group name)
		for _, term in ipairs(search_terms) do
			local escaped_term = vim.fn.escape(term, "\\[]^$.*~")
			vim.cmd(string.format([[syntax match RgResultsMatch "\c%s"]], escaped_term))
		end

		-- Define line number pattern
		vim.cmd([[syntax match RgResultsLineNr "^\d\+:" contained]])

		-- Define content pattern that contains the other patterns
		vim.cmd([[syntax match RgResultsContent "^\d\+:.*$" contains=RgResultsLineNr,RgResultsMatch]])
	end)
end

return M
