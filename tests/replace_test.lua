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
				vim.api.nvim_win_set_cursor(s.win, { line2_row, 0 })
				hit(s.buf, "n", " \\l")
				wait_done(s)
				assert(seen_prompt and seen_prompt:find("make 1 replacement", 1, true))
				assert(read_file(paths["a.lua"]):find("local alpha = 1\nlocal beta = 2\n", 1, true))
				assert(read_file(paths["b.lua"]):find("local alpha = 3", 1, true))

				-- Capture group replacement across repo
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
}
