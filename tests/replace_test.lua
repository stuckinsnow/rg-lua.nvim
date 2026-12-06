local rg_lua = require("rg-lua")
local replace_ui = require("rg-lua.replace.ui")

rg_lua.setup()

local function make_temp_repo(files)
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")
	local paths = {}
	for rel, content in pairs(files) do
		local full = dir .. "/" .. rel
		vim.fn.mkdir(vim.fn.fnamemodify(full, ":h"), "p")
		local f = assert(io.open(full, "wb"))
		f:write(content)
		f:close()
		paths[rel] = full
	end
	return dir, paths
end

local function read_file(path)
	local f = assert(io.open(path, "rb"))
	local c = f:read("*a")
	f:close()
	return c
end

local function wait_done(s)
	assert(
		vim.wait(3000, function()
			return not s.is_searching and s.debounce_timer == nil
		end, 20),
		"Timed out waiting for search"
	)
end

local function hit(buf, mode, lhs)
	for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
		if m.lhs == lhs then
			if m.expr == 1 then
				m.callback()
				vim.wait(50, function()
					return false
				end)
			else
				m.callback()
			end
			return
		end
	end
	error("Missing keymap " .. mode .. " " .. lhs)
end

local function with_repo(files, fn)
	local orig_cwd = vim.fn.getcwd()
	local dir, paths = make_temp_repo(files)
	local prev_confirm = replace_ui._confirm
	local prev_fzf = package.loaded["fzf-lua"]
	local prev_select = vim.ui.select

	vim.cmd("cd " .. vim.fn.fnameescape(dir))
	local ok, err = pcall(fn, dir, paths)

	rg_lua.close_replace()
	pcall(vim.cmd, "silent! %bwipeout!")
	replace_ui._confirm = prev_confirm
	package.loaded["fzf-lua"] = prev_fzf
	vim.ui.select = prev_select
	vim.cmd("cd " .. vim.fn.fnameescape(orig_cwd))
	vim.fn.delete(dir, "rf")

	if not ok then
		error(err)
	end
end

return {
	{
		name = "Tab cycles through all input fields in repo and file scopes",
		fn = function()
			with_repo({ ["a.lua"] = "local x = 1\n" }, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["a.lua"]))
				local s = rg_lua.replace({ start_insert = false })
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 4)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 6)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 8)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 10)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 12)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 13, "Expected Tab to land on Target row (13) in repo scope")
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 4)
				hit(s.buf, "n", "<S-Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 13)

				hit(s.buf, "n", " \\s")
				assert(s.scope == "file")
				vim.api.nvim_win_set_cursor(s.win, { 4, 0 })
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 6)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 8)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 9, "Expected Tab to land on Target row (9)")
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 4)
			end)
		end,
	},
	{
		name = "defers searching until Normal mode and never loops on render",
		fn = function()
			with_repo({ ["a.lua"] = "toggle_one\ntoggle_two\n" }, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["a.lua"]))
				local s = rg_lua.replace({ start_insert = false })

				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 3, 4, false, { "toggle" })
				vim.cmd("doautocmd TextChangedI")
				vim.wait(200, function()
					return false
				end)
				assert(s.search_seq == 0, "Must not search while typing in Insert mode")

				vim.cmd("doautocmd InsertLeave")
				wait_done(s)
				assert(s.search_seq == 1 and s.results.total_matches == 2)

				-- Deferred TextChanged after render must not re-trigger search
				vim.cmd("doautocmd TextChanged")
				vim.wait(250, function()
					return false
				end)
				assert(s.search_seq == 1, "Infinite render loop detected")
			end)
		end,
	},
	{
		name = "supports Files Filter, Paths, and Flags (-i, -w, -F)",
		fn = function()
			with_repo({
				["sub_a/one.lua"] = "Hello world\nhello world\nfoobar\nfoo\n",
				["sub_a/notes.txt"] = "Hello txt\n",
				["sub_b/two.lua"] = "Hello sub_b\n",
			}, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["sub_a/one.lua"]))
				local s = rg_lua.replace({ search = "Hello", prefill_filetype = false, start_insert = false })
				wait_done(s)
				assert(s.results.total_matches == 3, "Smart-case expected 3")

				-- Toggle ignore case via <leader>\c
				hit(s.buf, "n", " \\c")
				wait_done(s)
				assert(s.results.total_matches == 4, "Ignore-case expected 4")

				-- Files Filter: lua filetype
				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 7, 8, false, { "lua" })
				vim.cmd("doautocmd InsertLeave")
				wait_done(s)
				assert(s.results.total_files == 2 and s.results.total_matches == 3)

				-- Paths: restrict to sub_a
				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 9, 10, false, { "sub_a" })
				vim.cmd("doautocmd InsertLeave")
				wait_done(s)
				assert(s.results.total_files == 1 and s.results.total_matches == 2)

				-- Word flag -w
				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 3, 4, false, { "foo" })
				vim.api.nvim_buf_set_lines(s.buf, 11, 12, false, { "-w" })
				vim.cmd("doautocmd InsertLeave")
				wait_done(s)
				assert(s.results.total_matches == 1)
			end)
		end,
	},
	{
		name = "prompts confirmation, respects cancel, replaces single line, and supports $1 capture groups",
		fn = function()
			with_repo({
				["a.lua"] = "local alpha = 1\nlocal alpha = 2\nfn_one\n",
				["b.lua"] = "local alpha = 3\nfn_two\n",
			}, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["a.lua"]))
				local s = rg_lua.replace({ search = "alpha", replace = "beta", start_insert = false })
				wait_done(s)
				assert(s.results.total_matches == 3)

				-- Decline confirmation -> files untouched
				local seen_prompt = nil
				replace_ui._confirm = function(msg)
					seen_prompt = msg
					return 2
				end
				hit(s.buf, "n", " \\r")
				assert(seen_prompt and seen_prompt:find("Are you sure you want to make 3 replacements", 1, true))
				assert(read_file(paths["b.lua"]):find("alpha = 3", 1, true))

				-- Replace JUST a.lua line 2 via <leader>\l
				local line2_row = nil
				for r, t in pairs(s.line_targets) do
					if t.kind == "match" and t.file:match("a%.lua$") and t.lnum == 2 then
						line2_row = r
						break
					end
				end
				assert(line2_row)
				replace_ui._confirm = function(msg)
					seen_prompt = msg
					return 1
				end
				vim.api.nvim_set_current_win(s.results_win)
				vim.api.nvim_win_set_cursor(s.results_win, { line2_row, 0 })
				hit(s.results_buf, "n", " \\l")
				wait_done(s)
				assert(seen_prompt and seen_prompt:find("make 1 replacement", 1, true))
				assert(read_file(paths["a.lua"]):find("local alpha = 1\nlocal beta = 2\n", 1, true))
				assert(read_file(paths["b.lua"]):find("local alpha = 3", 1, true))

				-- Capture group replacement across repo
				vim.api.nvim_set_current_win(s.win)
				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 3, 4, false, { "fn_([a-z]+)" })
				vim.api.nvim_buf_set_lines(s.buf, 5, 6, false, { "method_$1" })
				vim.cmd("doautocmd InsertLeave")
				wait_done(s)
				assert(s.results.total_matches == 2)
				hit(s.buf, "n", " \\r")
				wait_done(s)
				assert(read_file(paths["a.lua"]):find("method_one", 1, true))
				assert(read_file(paths["b.lua"]):find("method_two", 1, true))
			end)
		end,
	},
	{
		name = "current-file mode searches and replaces unsaved buffer edits in memory",
		fn = function()
			with_repo({ ["a.lua"] = "saved line\n" }, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["a.lua"]))
				local buf = vim.api.nvim_get_current_buf()
				vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "unsaved_word here" })

				local s = rg_lua.replace_file({ search = "unsaved_word", replace = "updated_word", start_insert = false })
				wait_done(s)
				assert(s.results.total_matches == 1)

				replace_ui._confirm = function()
					return 1
				end
				hit(s.buf, "n", " \\r")
				wait_done(s)
				assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "updated_word here")
			end)
		end,
	},
	{
		name = "multi-select target picker sets Paths and <leader>q closes buffer-locally",
		fn = function()
			with_repo({
				["one.lua"] = "needle 1\n",
				["two.lua"] = "needle 2\n",
				["three.lua"] = "needle 3\n",
			}, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["one.lua"]))
				vim.cmd("badd " .. vim.fn.fnameescape(paths["two.lua"]))
				vim.cmd("badd " .. vim.fn.fnameescape(paths["three.lua"]))
				local src_buf = vim.api.nvim_get_current_buf()

				package.loaded["fzf-lua"] = {
					fzf_exec = function(items, opts)
						if opts.prompt == "Target Buffers> " then
							assert(opts.fzf_opts and opts.fzf_opts["--multi"] == true)
							local picks = {}
							for _, it in ipairs(items) do
								if it:find("one.lua", 1, true) or it:find("two.lua", 1, true) then
									table.insert(picks, it)
								end
							end
							opts.actions["default"](picks)
						end
					end,
				}
				vim.ui.select = function(_, _, cb)
					cb("Open Buffers...")
				end

				local s = rg_lua.replace_file({ search = "needle", start_insert = false })
				wait_done(s)
				assert(s.results.total_matches == 1)

				-- <CR> on Target row (line 9) triggers multi-select buffer picker
				vim.api.nvim_win_set_cursor(s.win, { 9, 0 })
				hit(s.buf, "n", "<CR>")
				wait_done(s)
				assert(s.scope == "repo" and s.results.total_matches == 2)

				-- <CR> on Target row in repo scope (line 13) can switch back to Current File
				vim.ui.select = function(_, _, cb)
					cb("Current File")
				end
				vim.api.nvim_win_set_cursor(s.win, { 13, 0 })
				hit(s.buf, "n", "<CR>")
				wait_done(s)
				assert(s.scope == "file" and s.results.total_matches == 1)

				-- Buffer-local isolation: <leader>q and <leader>\r do not leak to source buffer
				local leaked_q = vim.api.nvim_buf_call(src_buf, function()
					return vim.fn.maparg(" q", "n", false, true)
				end)
				local leaked_r = vim.api.nvim_buf_call(src_buf, function()
					return vim.fn.maparg(" \\r", "n", false, true)
				end)
				assert(vim.tbl_isempty(leaked_q) and vim.tbl_isempty(leaked_r))

				hit(s.buf, "n", " q")
				assert(replace_ui.get_state() == nil)
			end)
		end,
	},
	{
		name = "prefill_filetype and filetype option prefill Files Filter with current extension",
		fn = function()
			with_repo({
				["App.tsx"] = "const token = 1\n",
				["util.ts"] = "const token = 2\n",
			}, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["App.tsx"]))

				-- Per-call prefill_filetype = true prefills *.tsx and filters out util.ts
				local s = rg_lua.replace({ search = "token", prefill_filetype = true, start_insert = false })
				wait_done(s)
				assert(s.files_filter == "*.tsx", "Expected *.tsx, got: " .. tostring(s.files_filter))
				assert(s.results.total_files == 1 and s.results.total_matches == 1)

				-- Explicit filetype = ".ts" normalizes to *.ts
				local s2 = rg_lua.replace({ search = "token", filetype = ".ts", start_insert = false })
				wait_done(s2)
				assert(s2.files_filter == "*.ts", "Expected *.ts, got: " .. tostring(s2.files_filter))
				assert(s2.results.total_files == 1 and s2.results.total_matches == 1)

				-- Global config prefill_filetype = true applies to :RgReplace
				local prev_prefill = rg_lua.config.prefill_filetype
				rg_lua.config.prefill_filetype = true
				rg_lua.close_replace()
				vim.cmd("edit " .. vim.fn.fnameescape(paths["App.tsx"]))
				vim.cmd("RgReplace token")
				local s3 = replace_ui.get_state()
				wait_done(s3)
				assert(s3.files_filter == "*.tsx")
				rg_lua.config.prefill_filetype = prev_prefill
			end)
		end,
	},
	{
		name = "RgSearch opens unified panel in Search mode without Replace field and supports OR, AND, Unique, and save",
		fn = function()
			with_repo({
				["one.lua"] = "rg-lua alpha beta\nrg-lua alpha only\nbeta only\n",
				["two.txt"] = "alpha and beta together\nalpha second line\n",
			}, function(dir, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["one.lua"]))

				-- :RgSearch defaults to whole repo (no filetype prefill) and Search mode
				vim.cmd("RgSearch rg-lua")
				local s = replace_ui.get_state()
				wait_done(s)
				assert(s.mode == "search")
				assert(s.files_filter == "", "RgSearch should not prefill filetype by default")
				assert(s.results.total_matches == 2 and s.results.total_files == 1)

				-- Tab cycles Search(4) -> Filter(6) -> Paths(8) -> Flags(10) -> Target(11) -> Search(4)
				vim.api.nvim_win_set_cursor(s.win, { 4, 0 })
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 6)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 8)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 10)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 11)
				hit(s.buf, "n", "<Tab>")
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 4)

				-- <CR> on Search input when results are fresh focuses the bottom results split (never deletes/replaces!)
				hit(s.buf, "n", "<CR>")
				assert(vim.api.nvim_get_current_win() == s.results_win, "Expected <CR> in Search mode to focus results split")

				-- Multi-term OR mode via <leader>\a
				vim.api.nvim_set_current_win(s.win)
				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 3, 4, false, { "alpha beta" })
				hit(s.buf, "n", " \\a")
				wait_done(s)
				assert(s.query_mode == "or")
				assert(s.results.total_files == 2 and s.results.total_lines == 5)

				-- Multi-term line-level AND mode via <leader>\a (matches lines with BOTH alpha and beta)
				hit(s.buf, "n", " \\a")
				wait_done(s)
				assert(s.query_mode == "and")
				assert(s.results.total_files == 2 and s.results.total_lines == 2, "Expected 2 lines with both alpha and beta")
				-- Individual terms are highlighted separately (2 submatches on "rg-lua alpha beta")
				local first_m = s.results.files[1].matches[1]
				assert(#first_m.submatches == 2, "Expected 2 individual term submatches, got " .. #first_m.submatches)

				-- Unique files toggle via <leader>\u
				hit(s.buf, "n", " \\a") -- back to pattern
				wait_done(s)
				vim.bo[s.buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.buf, 3, 4, false, { "alpha" })
				vim.cmd("doautocmd InsertLeave")
				wait_done(s)
				assert(s.results.total_lines == 4)
				hit(s.buf, "n", " \\u")
				wait_done(s)
				assert(s.unique == true and s.results.total_lines == 2 and s.results.total_files == 2)

				-- Save results with `s` in results split
				local save_path = dir .. "/saved_out.txt"
				local prev_input = replace_ui._input
				replace_ui._input = function()
					return save_path
				end
				vim.api.nvim_set_current_win(s.results_win)
				hit(s.results_buf, "n", "s")
				replace_ui._input = prev_input
				local saved = read_file(save_path)
				assert(saved:find("Search: alpha", 1, true) and saved:find("Found 2 files:", 1, true))

				-- :RgSearch! forces filetype prefill
				rg_lua.close()
				vim.cmd("edit " .. vim.fn.fnameescape(paths["one.lua"]))
				vim.cmd("RgSearch! alpha")
				local s_bang = replace_ui.get_state()
				wait_done(s_bang)
				assert(s_bang.mode == "search" and s_bang.files_filter == "*.lua")
				assert(s_bang.results.total_files == 1)
			end)
		end,
	},
	{
		name = "RgFiles opens Files mode with file-level AND, OR toggle, marking, batch open, and mode promotion to Replace",
		fn = function()
			with_repo({
				["both_lines.lua"] = "local alpha = 1\nlocal filler = 2\nlocal beta = 3\n",
				["only_alpha.lua"] = "local alpha = 1\n",
				["only_beta.lua"] = "local beta = 2\n",
			}, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["only_alpha.lua"]))
				local src_win = vim.api.nvim_get_current_win()

				-- :RgFiles defaults to mode="files" and query_mode="and" (file-level AND across different lines!)
				vim.cmd("RgFiles alpha beta")
				local s = replace_ui.get_state()
				wait_done(s)
				assert(s.mode == "files" and s.query_mode == "and")
				assert(
					s.results.total_files == 1 and s.results.files[1].path:match("both_lines%.lua$"),
					"File-level AND should match file with alpha and beta on different lines"
				)

				-- Cycle query mode: AND -> Pattern -> OR
				hit(s.buf, "n", " \\a") -- pattern ("alpha beta" matches 0)
				wait_done(s)
				assert(s.query_mode == "pattern" and s.results.total_files == 0)

				hit(s.buf, "n", " \\a") -- OR (matches all 3 files!)
				wait_done(s)
				assert(s.query_mode == "or" and s.results.total_files == 3)

				-- Mark 2 files with `m` and open them with `O`
				local file_rows = {}
				for r, t in pairs(s.line_targets) do
					if t.kind == "file" then
						table.insert(file_rows, { row = r, file = t.file })
					end
				end
				table.sort(file_rows, function(a, b)
					return a.row < b.row
				end)
				assert(#file_rows == 3)

				vim.api.nvim_set_current_win(s.results_win)
				vim.api.nvim_win_set_cursor(s.results_win, { file_rows[1].row, 0 })
				hit(s.results_buf, "n", "m")
				vim.api.nvim_win_set_cursor(s.results_win, { file_rows[2].row, 0 })
				hit(s.results_buf, "n", "m")
				assert(s.marked_files[file_rows[1].file] == true and s.marked_files[file_rows[2].file] == true)

				hit(s.results_buf, "n", "O")
				assert(vim.api.nvim_get_current_win() == src_win)
				local opened_buf = vim.api.nvim_buf_get_name(0)
				assert(opened_buf:find(file_rows[1].file:gsub("^%./", ""), 1, true))

				-- Switch back to results split and promote directly to Replace mode with <leader>\r
				vim.api.nvim_set_current_win(s.results_win)
				hit(s.results_buf, "n", " \\r")
				wait_done(s)
				assert(s.mode == "replace")
				assert(vim.api.nvim_get_current_win() == s.win)
				assert(vim.api.nvim_win_get_cursor(s.win)[1] == 6, "Expected <leader>\\r to focus Replace row (6)")

				-- Cycle modes with <leader>\m: replace -> search -> files
				hit(s.buf, "n", " \\m")
				wait_done(s)
				assert(s.mode == "search")
				hit(s.buf, "n", " \\m")
				wait_done(s)
				assert(s.mode == "files")
			end)
		end,
	},
	{
		name = "split layout pins top form, crosses splits seamlessly, jumps on match CR, and opens fzf-lua on non-match CR or p",
		fn = function()
			with_repo({
				["a.lua"] = "line one\nlocal needle = 1\n",
				["b.lua"] = "local needle = 2\n",
			}, function(_, paths)
				vim.cmd("edit " .. vim.fn.fnameescape(paths["a.lua"]))
				local orig_win = vim.api.nvim_get_current_win()

				local fzf_calls = 0
				local fzf_items = nil
				package.loaded["fzf-lua"] = {
					fzf_exec = function(items)
						fzf_calls = fzf_calls + 1
						fzf_items = items
					end,
				}
				local prev_has_ui = replace_ui._has_ui
				replace_ui._has_ui = function()
					return true
				end

				vim.cmd("RgSearch needle")
				local s = replace_ui.get_state()
				wait_done(s)
				assert(s.results.total_files == 2)

				-- Pinned top form window + separate scrollable results window with winbar status
				assert(s.win ~= s.results_win and s.buf ~= s.results_buf)
				assert(vim.wo[s.win].winfixheight == true)
				assert(vim.wo[s.results_win].winbar:find("2 matches in 2 files", 1, true))

				-- Seamless j from Target row (row 11) crosses into results_win line 1, and k crosses back
				vim.api.nvim_set_current_win(s.win)
				vim.api.nvim_win_set_cursor(s.win, { 11, 0 })
				hit(s.buf, "n", "j")
				assert(vim.api.nvim_get_current_win() == s.results_win and vim.api.nvim_win_get_cursor(s.results_win)[1] == 1)

				hit(s.results_buf, "n", "k")
				assert(vim.api.nvim_get_current_win() == s.win and vim.api.nvim_win_get_cursor(s.win)[1] == 11)

				-- `p` in results split opens fzf-lua with all matching files
				vim.api.nvim_set_current_win(s.results_win)
				hit(s.results_buf, "n", "p")
				assert(fzf_calls == 1 and fzf_items and #fzf_items == 2, "Expected `p` in results to open fzf-lua")

				-- <CR> on a blank separator line inside results_buf also opens fzf-lua
				local blank_row = nil
				local res_lines = vim.api.nvim_buf_get_lines(s.results_buf, 0, -1, false)
				for i, l in ipairs(res_lines) do
					if l == "" and not s.line_targets[i] then
						blank_row = i
						break
					end
				end
				assert(blank_row, "Expected blank separator line in results_buf")
				vim.api.nvim_win_set_cursor(s.results_win, { blank_row, 0 })
				hit(s.results_buf, "n", "<CR>")
				assert(fzf_calls == 2, "Expected <CR> on non-match result line to open fzf-lua")

				-- <CR> on specific match line jumps to that exact file and line while keeping both splits open
				local target_row = nil
				for r, t in pairs(s.line_targets) do
					if t.kind == "match" and t.file:match("a%.lua$") and t.lnum == 2 then
						target_row = r
						break
					end
				end
				assert(target_row, "Expected match row for a.lua:2")
				vim.api.nvim_win_set_cursor(s.results_win, { target_row, 0 })
				hit(s.results_buf, "n", "<CR>")

				replace_ui._has_ui = prev_has_ui
				assert(vim.api.nvim_get_current_win() == orig_win)
				assert(vim.api.nvim_win_is_valid(s.win) and vim.api.nvim_win_is_valid(s.results_win))
				assert(vim.api.nvim_buf_get_name(0):match("a%.lua$"))
				assert(vim.api.nvim_win_get_cursor(0)[1] == 2)

				-- Closing the results split automatically closes the pinned top form split too
				vim.api.nvim_win_close(s.results_win, true)
				vim.wait(100, function()
					return not vim.api.nvim_win_is_valid(s.win)
				end, 10)
				assert(not vim.api.nvim_win_is_valid(s.win), "Expected sibling form window to close automatically")
			end)
		end,
	},
}
