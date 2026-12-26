local t = require("test.testutil")
local n = require("test.functional.testnvim")()

t.before_each(function()
  n.clear()
  n.exec_lua(function()
    vim.opt.runtimepath:append(vim.fn.getcwd())
  end)
end)

t.it("luma smoke tests", function()
  n.exec_lua([[dofile(vim.fn.getcwd() .. "/tests/smoke.lua")]])
end)
