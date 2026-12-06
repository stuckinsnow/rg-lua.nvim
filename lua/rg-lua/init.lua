local M = {}

-- Store configuration globally
M.config = {
	width_percent = 0.5, -- default width for side buffer
	use_main_buffer = false, -- use main buffer instead of side buffer
	prefill_filetype = true, -- prefill Files Filter with current file's extension (e.g. *.tsx)
}

function M.setup(opts)
	opts = opts or {}

	-- Merge user config with defaults
	M.config = vim.tbl_deep_extend("force", M.config, opts)

	-- Check dependencies
	if not M.check_dependencies() then
		return
	end

	-- Setup search and replace functionality
	require("rg-lua.search").setup()
	require("rg-lua.replace").setup()
end

function M.search(opts)
	return require("rg-lua.replace").open_search(opts)
end

function M.search_file(opts)
	return require("rg-lua.replace").open_search_file(opts)
end

function M.files(opts)
	return require("rg-lua.replace").open_files(opts)
end

function M.replace(opts)
	return require("rg-lua.replace").open(opts)
end

function M.replace_file(opts)
	return require("rg-lua.replace").open_file(opts)
end

function M.close()
	require("rg-lua.replace").close()
end

function M.close_replace()
	require("rg-lua.replace").close()
end

function M.check_dependencies()
	local dependencies = {
		{ cmd = "rg", name = "ripgrep" },
	}

	for _, dep in ipairs(dependencies) do
		if vim.fn.executable(dep.cmd) == 0 then
			vim.notify(dep.name .. " is not installed or not in PATH", vim.log.levels.ERROR)
			return false
		end
	end
	return true
end

return M
