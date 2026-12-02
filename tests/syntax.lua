-- Every .lua file of the resource parsed as CfxLua parses it (backtick hashes allowed), nothing run.
-- lua54 tests/syntax.lua <file> ...
local bad = 0
for i = 1, #arg do
    local f = io.open(arg[i], 'rb')
    if not f then
        print('no file ' .. arg[i])
        os.exit(1)
    end
    local text = f:read('a')
    f:close()
    text = text:gsub('`([%w_]+)`', '0')
    local ok, err = load(text, '@' .. arg[i])
    if not ok then
        bad = bad + 1
        print(err)
    end
end
print(('%d files, %d with errors'):format(#arg, bad))
os.exit(bad == 0 and 0 or 1)
