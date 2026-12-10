---@class luma.TavilyResult
---@field title? string
---@field content? string
---@field url? string

---@class luma.TavilyResponse
---@field answer? string
---@field results? luma.TavilyResult[]

local M = {}
local next_id = 0

---Search Tavily in the current task; closing the task cancels the HTTP request.
---@async
---@param query string
---@return string
function M.search(query)
  local cfg = require("luma.config").get().web_search
  next_id = next_id + 1
  local id = next_id
  local started = vim.uv.hrtime()
  local debug = require("luma.debug")
  debug.log("web.start", { id = id, query_bytes = #query, max_results = cfg.max_results or 5 })
  local api_key, key_err = require("luma.request").api_key(cfg.api_key)
  if key_err or not api_key then
    error(key_err or "@web_search requires web_search.api_key", 0)
  end

  ---@type any
  local err, response = vim.async.await(function(done)
    return vim.net.request("POST", cfg.url, {
      retry = 0,
      headers = { ["Content-Type"] = "application/json" },
      body = vim.json.encode({
        api_key = api_key,
        query = query,
        max_results = cfg.max_results or 5,
        include_answer = true,
      }),
    }, done)
  end)
  if err then
    local message = tostring(err)
    debug.log("web.error", {
      id = id,
      elapsed_ms = math.floor((vim.uv.hrtime() - started) / 1000000),
      error = message,
    })
    error(message, 0)
  end
  local ok, data = pcall(vim.json.decode, assert(response).body)
  if not ok or type(data) ~= "table" then
    error("invalid Tavily response", 0)
  end
  local lines = {}
  if data.answer and data.answer ~= "" then
    lines[#lines + 1] = data.answer
  end
  for i, item in ipairs(data.results or {}) do
    lines[#lines + 1] = ("[%d] %s\n%s\n%s"):format(
      i,
      item.title or "Result",
      item.content or "",
      item.url or ""
    )
  end
  local content = table.concat(lines, "\n\n")
  debug.log("web.done", {
    id = id,
    elapsed_ms = math.floor((vim.uv.hrtime() - started) / 1000000),
    results = #(data.results or {}),
    output_bytes = #content,
  })
  return content
end

---Expand web context within the caller's task, without transferring request ownership.
---@async
---@param text string
---@return string
function M.inject(text)
  if not text:find("@web_search", 1, true) then
    return text
  end
  local query = vim.trim(text:gsub("@web_search", ""))
  local results = M.search(query)
  return ("%s\n\n<web_search>\n%s\n</web_search>"):format(query, results)
end

return M
