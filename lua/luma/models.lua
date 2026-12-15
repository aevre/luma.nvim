local M = {}

---@return luma.ModelConfig[]
function M.list()
  return require("luma.config").get().models
end

---@param name string
---@return luma.ModelConfig?
function M.get(name)
  return require("luma.config").model(name)
end

---@return string[]
function M.names()
  local names = {} ---@type string[]
  for _, model in ipairs(M.list()) do
    names[#names + 1] = model.name
  end
  return names
end

---@param current? string
---@param prompt string
---@param on_choice fun(name: string)
function M.select(current, prompt, on_choice)
  local names = M.names()
  -- vim.ui.select has no portable preselection option.
  for i, name in ipairs(names) do
    if name == current then
      table.insert(names, 1, table.remove(names, i))
      break
    end
  end
  vim.ui.select(names, {
    prompt = prompt,
    format_item = function(name)
      return name == current and (name .. " (current)") or name
    end,
  }, function(name)
    if name and name ~= current then
      on_choice(name)
    end
  end)
end

return M
