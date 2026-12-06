-- Run all rg-lua tests in headless Neovim:
--   nvim --headless -u NONE --cmd "let mapleader = ' '" --cmd "set rtp+=." -l tests/run.lua

local test_files = {
	"tests/parse_test.lua",
	"tests/results_test.lua",
	"tests/replace_test.lua",
}

local passed = 0
local failed = 0

for _, file in ipairs(test_files) do
	local suite = dofile(file)
	print("\n[" .. file .. "]")
	for _, case in ipairs(suite) do
		local ok, err = pcall(case.fn)
		if ok then
			passed = passed + 1
			print("  ✓ " .. case.name)
		else
			failed = failed + 1
			print("  ✕ " .. case.name)
			print("    " .. tostring(err))
		end
	end
end

print(string.format("\nResults: %d passed, %d failed", passed, failed))
if failed > 0 then
	os.exit(1)
end
