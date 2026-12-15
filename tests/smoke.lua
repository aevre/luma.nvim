local root = vim.fn.getcwd()
local win_dir = vim.env.WIN_NVIM or vim.fs.normalize(root .. "/../win.nvim")
local animate_dir = vim.env.ANIMATE_NVIM or vim.fs.normalize(root .. "/../animate.nvim")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:prepend(win_dir)
vim.opt.runtimepath:prepend(animate_dir)

local function test_config()
  require("luma")._bootstrap()
  assert(vim.api.nvim_get_hl(0, { name = "LumaLoadingBorder" }).link == "FloatBorder")
  assert(vim.api.nvim_get_hl(0, { name = "LumaResultBorder" }).link == "FloatTitle")
  package.loaded["luma.config"] = nil
  local config = require("luma.config")
  local value = config.setup({
    prompt = "test",
    ui = { width = 0.5 },
    models = {
      local_ollama = { backend = "ollama", model = "qwen2.5-coder" },
      local_llama = { backend = "llama.cpp", model = "bartowski/codegemma-2b-GGUF:Q6_K" },
      remote = { backend = "openai", model = "test-model", api_key = "TEST_KEY" },
    },
    model = "local_ollama",
  })
  assert(value.prompt == "test" and value.debug == false)
  assert(value.ui.width == 0.5 and value.ui.height == 0.8)
  assert(#value.models == 3 and value.models[1].name == "local_llama")
  assert(value.models[1].url == "http://127.0.0.1:8080/v1/chat/completions")
  assert(value.models[2].url == "http://127.0.0.1:11434/api/chat")
  assert(value.models[3].url == "https://api.openai.com/v1/chat/completions")
  local again = config.setup({ models = { { name = "only", backend = "ollama", model = "tiny" } } })
  assert(again.model == "only" and #again.models == 1)
  local original_notify = vim.notify
  local message
  rawset(vim, "notify", function(text, level)
    message = { text = text, level = level }
  end)
  config.setup({ debug = true, models = { { name = "only", backend = "ollama", model = "tiny" } } })
  require("luma.debug").log("test.event", { messages = 2, input_bytes = 10 })
  rawset(vim, "notify", original_notify)
  assert(message and message.level == vim.log.levels.DEBUG)
  assert(message.text == "luma debug: test.event input_bytes=10 messages=2")
  config.setup({ models = { { name = "only", backend = "ollama", model = "tiny" } } })
end

local function test_openai_parser()
  local chunks = {}
  local parse = require("luma.backend").openai_parser(function(text)
    chunks[#chunks + 1] = text
  end)
  assert(not parse('data: {"choices":[{"delta":{"content":"hel', false))
  assert(
    not parse(
      'lo"},"finish_reason":null}]}\n\ndata: {"choices":[{"delta":{"content":"!"},"finish_reason":null}]}\n\n',
      false
    )
  )
  local done, err = parse("data: [DONE]\n\n", false)
  assert(done and not err)
  assert(table.concat(chunks) == "hello!")

  parse = require("luma.backend").openai_parser(function(text)
    chunks[#chunks + 1] = text
  end)
  assert(not parse('data: {"choices":[{"delta":{"content":null}}]}\n\n', false))
  assert(not parse('data: {"choices":[{"delta":{"content":"ok"}}]}\n\n', false))
  assert(table.concat(chunks) == "hello!ok")
end

local function test_openai_json_fallback()
  local chunks = {}
  local parse = require("luma.backend").openai_parser(function(text)
    chunks[#chunks + 1] = text
  end)
  local done, err = parse('{"choices":[{"message":{"content":"fallback"}}]}', true)
  assert(done and not err and table.concat(chunks) == "fallback")

  parse = require("luma.backend").openai_parser(function() end)
  done, err = parse('{"error":{"message":"provider rejected request"}}', true)
  assert(not done and err == "provider rejected request")
end

local function test_reasoning_response()
  local backend = require("luma.backend")
  local answer, thinking = {}, {}
  local parse = backend.openai_parser(
    function(text)
      answer[#answer + 1] = text
    end,
    nil,
    function(text)
      thinking[#thinking + 1] = text
    end
  )
  assert(
    not parse('data: {"choices":[{"delta":{"reasoning_content":"think","content":null}}]}\n\n')
  )
  assert(not parse('data: {"choices":[{"delta":{"reasoning_content":" more"}}]}\n\n'))
  assert(not parse('data: {"choices":[{"delta":{"content":"answer"}}]}\n\n'))
  local done = parse("data: [DONE]\n\n")
  assert(done and table.concat(thinking) == "think more" and table.concat(answer) == "answer")
  local model = { backend = "llama.cpp" }
  local text, err, reasoning = backend.parse_response(
    model,
    '{"choices":[{"message":{"content":"answer","reasoning_content":"think"}}]}'
  )
  assert(text == "answer" and not err and reasoning == "think")
  text, err, reasoning = backend.parse_response(
    model,
    '{"choices":[{"message":{"content":null,"reasoning_content":"unfinished"}}]}'
  )
  assert(text == nil and err and reasoning == "unfinished")
end

local function test_non_stream_reasoning_request()
  local original_system = vim.system
  local config = require("luma.config")
  config.setup({
    models = { { name = "think", backend = "llama.cpp", model = "test", stream = false } },
  })
  local answer, thinking, completed, failure = "", "", false, nil
  rawset(vim, "system", function(_, opts, callback)
    opts.stdout(nil, '{"choices":[{"message":{"content":"answer","reasoning_content":"thought"}}]}')
    vim.schedule(function()
      callback({ code = 0, stderr = "" })
    end)
    return { kill = function() end }
  end)
  require("luma.request").start(assert(config.model("think")), {}, {
    on_delta = function(text)
      answer = answer .. text
    end,
    on_reasoning = function(text)
      thinking = thinking .. text
    end,
    on_error = function(err)
      failure = err
    end,
    on_done = function()
      completed = true
    end,
  })
  assert(vim.wait(100, function()
    return completed or failure ~= nil
  end))
  assert(completed and not failure and answer == "answer" and thinking == "thought")
  rawset(vim, "system", original_system)
end

local function test_ollama_parser()
  local chunks = {}
  local parse = require("luma.backend").ollama_parser(function(text)
    chunks[#chunks + 1] = text
  end)
  assert(not parse('{"message":{"content":"one"},"done":false}\n{"message":{"content":"tw', false))
  local done, err = parse('o"},"done":false}\n{"message":{"content":""},"done":true}\n', false)
  assert(done and not err)
  assert(table.concat(chunks) == "onetwo")
end

local function test_ollama_think_option()
  local model = {
    name = "test",
    url = "http://test",
    backend = "ollama",
    model = "qwen3.5:4b",
    stream = true,
    think = false,
  }
  local body = require("luma.backend").body(model, {}, require("luma.config").get())
  assert(body.think == false and body.stop == nil and body.chat_template_kwargs == nil)
  model.backend = "openai"
  body = require("luma.backend").body(model, {}, require("luma.config").get())
  assert(body.stop == nil and body.chat_template_kwargs == nil)
  model.backend = "llama.cpp"
  model.think = nil
  body = require("luma.backend").body(model, {}, require("luma.config").get())
  assert(body.chat_template_kwargs == nil)
  model.think = false
  body = require("luma.backend").body(model, {}, require("luma.config").get())
  assert(body.chat_template_kwargs.enable_thinking == false and body.think == nil)
  model.think = true
  body = require("luma.backend").body(model, {}, require("luma.config").get())
  assert(body.chat_template_kwargs.enable_thinking == true)
end

local function test_empty_response()
  local original_system = vim.system
  local original_notify = vim.notify
  local error_message
  local debug_message
  require("luma.config").setup({
    debug = true,
    models = { { name = "test", backend = "ollama", model = "test", stream = false } },
  })
  rawset(vim, "notify", function(text, level)
    if level == vim.log.levels.DEBUG and text:find("request.error", 1, true) then
      debug_message = text
    end
  end)
  rawset(vim, "system", function(_, opts, callback)
    opts.stdout(nil, '{"message":{"content":""}}')
    vim.schedule(function()
      callback({ code = 0, stdout = "", stderr = "" })
    end)
    return { kill = function() end }
  end)
  require("luma.request").start({
    name = "test",
    backend = "ollama",
    model = "test",
    url = "http://test",
    stream = false,
  }, {}, {
    on_delta = function() end,
    on_error = function(err)
      error_message = err
    end,
    on_done = function()
      error("empty response must not complete successfully")
    end,
  })
  vim.wait(50, function()
    return error_message ~= nil
  end)
  rawset(vim, "system", original_system)
  rawset(vim, "notify", original_notify)
  require("luma.config").setup({
    models = { { name = "test", backend = "ollama", model = "test" } },
  })
  assert(error_message == "provider returned an empty response")
  assert(debug_message and debug_message:find("response_bytes=26", 1, true))
  assert(debug_message:find("response_chunks=1", 1, true))
  assert(debug_message:find("response_events=1", 1, true))
  assert(debug_message:find("response_last=message:table,content:string(0 bytes)", 1, true))
end

local function test_reasoning_only_debug()
  local original_system, original_notify = vim.system, vim.notify
  local failure, log
  require("luma.config").setup({
    debug = true,
    models = { { name = "think", backend = "llama.cpp", model = "test" } },
  })
  rawset(vim, "notify", function(text, level)
    if level == vim.log.levels.DEBUG and text:find("request.error", 1, true) then
      log = text
    end
  end)
  rawset(vim, "system", function(_, opts, callback)
    opts.stdout(
      nil,
      'data: {"choices":[{"delta":{"reasoning_content":"private thought","content":null}}]}\n\n'
    )
    opts.stdout(
      nil,
      'data: {"choices":[{"delta":{},"finish_reason":"length"}],"usage":{"completion_tokens":42}}\n\n'
    )
    opts.stdout(nil, "data: [DONE]\n\n")
    vim.schedule(function()
      callback({ code = 0, stderr = "" })
    end)
    return { kill = function() end }
  end)
  require("luma.request").start(assert(require("luma.config").model("think")), {}, {
    on_delta = function()
      error("reasoning must not be an answer")
    end,
    on_error = function(err)
      failure = err
    end,
  })
  assert(vim.wait(100, function()
    return failure ~= nil
  end))
  rawset(vim, "system", original_system)
  rawset(vim, "notify", original_notify)
  assert(failure == "provider returned an empty response")
  assert(log and log:find("answer_bytes=0", 1, true))
  assert(log:find("reasoning_bytes=15", 1, true))
  assert(log:find("finish_reason=length", 1, true))
  assert(log:find("completion_tokens=42", 1, true))
  assert(not log:find("private thought", 1, true))
end

local function test_stream_response_debug_shape()
  local original_system = vim.system
  local original_notify = vim.notify
  local logs = {}
  local completed = false
  require("luma.config").setup({
    debug = true,
    models = { { name = "test", backend = "openai", model = "test" } },
  })
  rawset(vim, "notify", function(text, level)
    if level == vim.log.levels.DEBUG then
      logs[#logs + 1] = text
    end
  end)
  rawset(vim, "system", function(_, opts, callback)
    opts.stdout(nil, 'data: {"choices":[{"delta":{"content":"private output"}}]}\n\n')
    opts.stdout(nil, 'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n')
    opts.stdout(nil, "data: [DONE]\n\n")
    vim.schedule(function()
      callback({ code = 0, stdout = "", stderr = "" })
    end)
    return { kill = function() end }
  end)
  require("luma.request").start({
    name = "test",
    backend = "openai",
    model = "test",
    url = "http://test",
    stream = true,
  }, {}, {
    on_delta = function(text)
      assert(text == "private output")
    end,
    on_error = function(err)
      error(err)
    end,
    on_done = function()
      completed = true
    end,
  })
  assert(vim.wait(100, function()
    return completed
  end))
  rawset(vim, "system", original_system)
  rawset(vim, "notify", original_notify)
  require("luma.config").setup({
    models = { { name = "test", backend = "openai", model = "test" } },
  })
  local output = table.concat(logs, "\n")
  assert(output:find("response_events=2", 1, true))
  assert(output:find("response_first=choices:table,delta:table,content:string(14 bytes)", 1, true))
  assert(
    output:find("response_last=choices:table,delta:table,finish_reason:string,finish=stop", 1, true)
  )
  assert(not output:find("private output", 1, true))
end

local function test_large_request_body_uses_stdin()
  local original_system = vim.system
  local completed = false
  local prompt = string.rep("x", 256 * 1024)
  rawset(vim, "system", function(args, opts, callback)
    assert(vim.tbl_contains(args, "@-"))
    assert(not vim.tbl_contains(args, prompt))
    assert(type(opts.stdin) == "string" and #opts.stdin > #prompt)
    local body = vim.json.decode(opts.stdin)
    assert(body.messages[2].content == prompt)
    opts.stdout(nil, '{"message":{"content":"ok"}}')
    vim.schedule(function()
      callback({ code = 0, stdout = "", stderr = "" })
    end)
    return { kill = function() end }
  end)
  require("luma.request").start({
    name = "test",
    backend = "ollama",
    model = "test",
    url = "http://test",
    stream = false,
  }, {
    { role = "system", content = "test" },
    { role = "user", content = prompt },
  }, {
    on_delta = function(text)
      assert(text == "ok")
    end,
    on_error = function(err)
      error(err)
    end,
    on_done = function()
      completed = true
    end,
  })
  assert(vim.wait(50, function()
    return completed
  end))
  rawset(vim, "system", original_system)
end

local function test_llama_cpp_request()
  local original_system = vim.system
  local config = require("luma.config")
  for _, stream in ipairs({ true, false }) do
    local output, completed, failure = {}, false, nil
    local model = {
      name = "local",
      backend = "llama.cpp",
      model = "bartowski/codegemma-2b-GGUF:Q6_K",
      url = "http://127.0.0.1:12312/v1/chat/completions",
      stream = stream,
    }
    if not stream then
      model.api_key = "test-key"
    end
    config.setup({ models = { model } })
    rawset(vim, "system", function(args, opts, callback)
      assert(args[#args] == model.url)
      assert(vim.tbl_contains(args, "Authorization: Bearer test-key") == not stream)
      local body = vim.json.decode(opts.stdin)
      assert(body.model == model.model and body.stream == stream)
      assert(vim.deep_equal(body.stop, { "<|im_end|>", "<|im_start|>", "<|file_separator|>" }))
      assert(body.chat_template_kwargs == nil)
      if stream then
        opts.stdout(nil, 'data: {"choices":[{"delta":{"content":"hel')
        opts.stdout(nil, 'lo"}}]}\n\ndata: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n')
        opts.stdout(nil, "data: [DONE]\n\n")
      else
        opts.stdout(nil, '{"choices":[{"message":{"content":"hello"}}]}')
      end
      vim.schedule(function()
        callback({ code = 0, stdout = "", stderr = "" })
      end)
      return { kill = function() end }
    end)
    require("luma.request").start(model, { { role = "user", content = "hi" } }, {
      on_delta = function(text)
        output[#output + 1] = text
      end,
      on_error = function(err)
        failure = err
      end,
      on_done = function()
        completed = true
      end,
    })
    assert(vim.wait(100, function()
      return completed or failure ~= nil
    end))
    assert(
      not failure and table.concat(output) == "hello",
      tostring(failure) .. ": " .. table.concat(output)
    )
  end
  rawset(vim, "system", original_system)
  config.setup({ models = { { name = "only", backend = "ollama", model = "tiny" } } })
end

local function test_api_key_callback()
  local api_key = require("luma.request").api_key
  local key, err = api_key(function()
    return "test-key"
  end)
  assert(key == "test-key" and err == nil)
  key, err = api_key(function()
    error("key unavailable")
  end)
  assert(key == nil and err and err:find("key unavailable", 1, true))
end

local function test_request_cancellation()
  local original_system = vim.system
  local stdout, complete
  local closed = 0
  rawset(vim, "system", function(_, opts, callback)
    stdout, complete = opts.stdout, callback
    return {
      close = function(_, on_close)
        closed = closed + 1
        if on_close then
          on_close()
        end
      end,
    }
  end)
  local callbacks = 0
  local function unexpected()
    callbacks = callbacks + 1
  end
  local handle = require("luma.request").start({
    name = "test",
    backend = "ollama",
    model = "test",
    url = "http://test",
    stream = true,
  }, {}, { on_delta = unexpected, on_error = unexpected, on_done = unexpected })
  assert(vim.wait(100, function()
    return stdout ~= nil
  end))
  handle.kill()
  handle.kill()
  stdout(nil, '{"message":{"content":"late"}}\n')
  complete({ code = 0, stdout = "", stderr = "" })
  vim.wait(20, function()
    return callbacks > 0
  end)
  rawset(vim, "system", original_system)
  assert(closed == 1 and callbacks == 0)
end

local function test_web_search()
  local original_request = vim.net.request
  local callback
  local closed = 0
  rawset(vim.net, "request", function(method, url, opts, on_response)
    assert(method == "POST" and url == "https://api.tavily.com/search")
    assert(opts.retry == 0 and opts.headers["Content-Type"] == "application/json")
    local body = vim.json.decode(opts.body)
    assert(body.api_key == "test-key" and body.query == "query" and body.include_answer)
    callback = on_response
    return {
      close = function(_, on_close)
        closed = closed + 1
        if on_close then
          on_close()
        end
      end,
    }
  end)
  require("luma.config").get().web_search.api_key = function()
    return "test-key"
  end
  local web = require("luma.web")
  local function search()
    return vim.async.run(function()
      ---@diagnostic disable-next-line: return-type-mismatch -- LuaLS loses vim.async.run task result type.
      return web.search("query")
    end)
  end
  local task = search()
  callback(nil, {
    body = vim.json.encode({
      answer = "answer",
      results = {
        { title = "title", content = "snippet", url = "https://example.com" },
      },
    }),
  })
  assert(task:wait(100) == "answer\n\n[1] title\nsnippet\nhttps://example.com")
  task = search()
  callback("Request failed with status 401")
  local ok, err = task:pwait(100)
  assert(not ok and tostring(err):find("Request failed with status 401", 1, true))
  task = search()
  callback(nil, { body = "invalid" })
  ok, err = task:pwait(100)
  assert(not ok and tostring(err):find("invalid Tavily response", 1, true))
  local completed_closes = closed
  task = search()
  task:close()
  task:close()
  callback("Request closed")
  local cancelled = not task:pwait(100)
  assert(cancelled and closed == completed_closes + 1)
  rawset(vim.net, "request", original_request)
  require("luma.config").get().web_search.api_key = nil
end

local function test_visual_selection()
  local original = vim.api.nvim_get_current_buf()
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(scratch)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { "    model = spec.model,", "next line" })
  vim.fn.setpos("'<", { 0, 1, 5, 0 })
  vim.fn.setpos("'>", { 0, 1, 9, 0 })
  local text, range = require("luma.context").visual()
  assert(text == "model" and type(range) == "table")
  assert(range.start_line == 1 and range.start_col == 5)
  assert(range.end_line == 1 and range.end_col == 9)
  vim.fn.setpos("'<", { 0, 1, 1, 0 })
  vim.fn.setpos("'>", { 0, 1, 100, 0 })
  text, range = require("luma.context").visual()
  assert(text == "    model = spec.model," and type(range) == "table")
  assert(range.end_col == #"    model = spec.model,")
  vim.fn.setpos("'<", { 0, 1, 13, 0 })
  vim.fn.setpos("'>", { 0, 2, 4, 0 })
  text = require("luma.context").visual()
  assert(text == "spec.model,\nnext")
  vim.api.nvim_set_current_buf(original)
  vim.api.nvim_buf_delete(scratch, { force = true })
end

local function test_context_completion()
  local context = require("luma.context")
  local start_col, items = context.complete("ask /b", 6)
  assert(start_col == 5 and vim.deep_equal(items, { "/buffer" }))

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local file = dir .. "/example.lua"
  vim.fn.writefile({ "return true" }, file)
  start_col, items = context.complete("/file " .. dir .. "/exa", #(dir .. "/exa") + 6)
  assert(start_col and items and vim.tbl_contains(items, file))

  local target = vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_name(target, dir .. "/target.lua")
  vim.api.nvim_buf_set_lines(target, 0, -1, false, { "target buffer" })
  start_col, items = context.complete("/buffer tar", 11)
  assert(start_col == 9 and items)
  local match = vim.tbl_filter(function(item)
    return item.word == tostring(target)
  end, items)
  assert(#match == 1 and match[1].abbr:match("target.lua$"))
  local expanded =
    assert(context.expand("review /buffer " .. target, { bufnr = vim.api.nvim_get_current_buf() }))
  assert(expanded:find("target buffer", 1, true))
  vim.api.nvim_buf_delete(target, { force = true })
  vim.fn.delete(dir, "rf")
end

local function test_history()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local opts = { path = dir, max = 2 }
  local history = require("luma.history")
  local session = {
    id = "roundtrip",
    model = "test",
    messages = { { role = "user", content = "hello" } },
  }
  local id, err = history.save(session, opts)
  assert(id == "roundtrip" and not err)
  local loaded = assert(history.load(id, opts))
  assert(loaded.model == "test" and loaded.messages[1].content == "hello")
  history.save({ id = "second", model = "test", messages = {} }, opts)
  history.save({ id = "third", model = "test", messages = {} }, opts)
  assert(#history.list(opts) == 2)
  assert(history.delete("second", opts))
  assert(not history.load("second", opts))
  local unsafe, unsafe_err = history.delete("../third", opts)
  assert(not unsafe and unsafe_err == "invalid history id")
  history.save({ id = "shared", model = "test", messages = {} }, opts)
  local tool_opts = { path = dir .. "/tools/translate", max = 2 }
  history.save({ id = "shared", model = "test", messages = {} }, tool_opts)
  assert(history.delete("shared", tool_opts))
  assert(history.load("shared", opts) and not history.load("shared", tool_opts))
  local original_history = require("luma.config").get().history
  require("luma.config").get().history = opts
  history.save(
    { id = "encoded", model = "test", messages = {} },
    { scope = "tool", tool = "translate/zh" }
  )
  local scopes = history.scopes()
  assert(vim.tbl_contains(
    vim.tbl_map(function(scope)
      return scope.tool
    end, scopes),
    "translate/zh"
  ))
  assert(history.delete("encoded", { scope = "tool", tool = "translate/zh" }))
  local blocked = dir .. "/not-a-directory"
  vim.fn.writefile({ "file" }, blocked)
  local failed, mkdir_err = history.save(
    { id = "failed", messages = {} },
    { path = blocked .. "/child" }
  )
  assert(not failed and mkdir_err and mkdir_err:find("failed to create history directory", 1, true))
  require("luma.config").get().history = original_history
  local cleared = assert(history.clear(opts))
  assert(cleared.deleted == 2 and #cleared.failed == 0 and #history.list(opts) == 0)
  vim.fn.delete(dir, "rf")
end

local function test_tools_registry()
  local original_buf = vim.api.nvim_get_current_buf()
  local history_dir = vim.fn.tempname()
  require("luma.config").setup({
    history = { path = history_dir, max = 20 },
    model = "only",
    models = {
      { name = "only", backend = "ollama", model = "tiny" },
      { name = "alternate", backend = "ollama", model = "alternate" },
    },
  })
  local tools = require("luma.tools")
  local invalid_generate = { title = "invalid" } ---@type any
  local ok, err = pcall(tools.generate, invalid_generate)
  assert(not ok and type(err) == "string" and err:match("requires string system and user fields"))
  local request = require("luma.request")
  local original_start = request.start
  local received
  local killed = 0
  local late_completed = false
  local callbacks, finish
  rawset(request, "start", function(model, messages, opts)
    received = { model = model, messages = messages }
    callbacks = opts
    return {
      close = function()
        killed = killed + 1
      end,
      on_complete = function(_, callback)
        finish = callback
      end,
    }
  end)
  local handle = tools.generate({
    system = "system",
    user = "user",
    model = "only",
    loading = false,
    on_done = function()
      late_completed = true
    end,
  })
  assert(received.model.name == "only")
  assert(received.messages[1].content == "system" and received.messages[2].content == "user")
  assert(vim.fn.maparg("<C-c>", "n", false, true).desc == "Cancel Luma task")
  handle.cancel()
  handle.kill()
  finish(nil)
  assert(killed == 1 and not late_completed)
  assert(vim.fn.maparg("<C-c>", "n", false, true).buffer ~= 1)
  tools.generate({ system = "system", user = "user", model = "only", loading = false })
  assert(vim.fn.maparg("<C-c>", "n", false, true).desc == "Cancel Luma task")
  finish("test error")
  assert(vim.fn.maparg("<C-c>", "n", false, true).buffer ~= 1)
  local history_panel
  tools.generate({
    system = "system",
    user = "remember me",
    model = "only",
    tool = "translate",
    editable = true,
    loading = false,
    on_done = function(_, output)
      history_panel = output
    end,
  })
  callbacks.on_delta("translated")
  finish(nil)
  local saved = require("luma.history").list({ scope = "tool", tool = "translate" })
  assert(#saved == 1 and saved[1].kind == "generate" and saved[1].tool == "translate")
  assert(
    saved[1].messages[1].content == "remember me" and saved[1].messages[2].content == "translated"
  )
  require("luma.session").set_model("alternate")
  tools.generate({ system = "system", user = "user", loading = false })
  assert(received.model.name == "alternate")
  require("luma.session").set_model("only")
  assert(vim.bo[history_panel.buf].modifiable)
  vim.api.nvim_buf_set_lines(history_panel.buf, 0, -1, false, { "edited result" })
  assert(history_panel:get_text() == "edited result")
  history_panel:destroy()
  tools.generate({
    system = "system",
    user = "forget me",
    model = "only",
    tool = "translate",
    history = false,
    loading = false,
    on_done = function(_, output)
      history_panel = output
    end,
  })
  callbacks.on_delta("not saved")
  finish(nil)
  assert(#require("luma.history").list({ scope = "tool", tool = "translate" }) == 1)
  assert(not vim.bo[history_panel.buf].modifiable)
  assert(history_panel:get_text() == "not saved")
  history_panel:destroy()
  vim.api.nvim_set_current_buf(original_buf)
  rawset(request, "start", original_start)
  local called
  tools.setup({
    custom = function(ctx)
      called = ctx.has_range
    end,
    prompt_tool = {
      system = "Return a short answer.",
      source = "buffer",
    },
    ask = false,
  })
  assert(tools.get("custom") and tools.get("prompt_tool"))
  assert(not tools.get("ask"))
  tools.run("custom", true)
  assert(called == true)
  assert(vim.tbl_contains(tools.names(), "prompt_tool"))

  local declarative_original = vim.api.nvim_get_current_buf()
  local declarative_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(declarative_buf)
  vim.api.nvim_buf_set_lines(declarative_buf, 0, -1, false, { "one", "two", "three" })
  local original_generate = tools.generate
  local generated
  rawset(tools, "generate", function(spec)
    generated = spec
    return spec
  end)
  local invalid_tool = { source = "unknown", system = "invalid" } ---@type any
  tools.setup({
    auto = {
      system = "auto system",
      instruction = "auto instruction",
    },
    buffer = {
      source = "buffer",
      system = function(_, input)
        return "buffer system: " .. input
      end,
    },
    prompt = {
      source = "prompt",
      input_title = "Question: ",
      system = "prompt system",
    },
    invalid = invalid_tool,
  })
  tools.run("auto", false)
  assert(generated.system == "auto system")
  assert(generated.user == "auto instruction\n\none\ntwo\nthree")
  local visual = tools.visual
  rawset(tools, "visual", function()
    return "selected", { bufnr = vim.api.nvim_get_current_buf() }
  end)
  tools.setup({
    auto = { system = "auto" },
    selection = { source = "selection", system = "selection" },
    buffer = { source = "buffer", system = "buffer" },
  })
  tools.run("auto", true)
  assert(generated.user == "selected")
  tools.run("selection", true)
  assert(generated.user == "selected")
  tools.run("buffer", true)
  assert(generated.user == "one\ntwo\nthree")
  local selection_ok = pcall(tools.run, "selection", false)
  assert(selection_ok and generated.user == "one\ntwo\nthree")
  rawset(tools, "visual", visual)
  tools.setup({
    auto = { system = "auto system", instruction = "auto instruction" },
    buffer = {
      source = "buffer",
      system = function(_, input)
        return "buffer system: " .. input
      end,
    },
    prompt = {
      source = "prompt",
      input_title = "Question: ",
      system = "prompt system",
    },
    invalid = invalid_tool,
  })
  tools.run("buffer", true)
  assert(generated.system == "buffer system: one\ntwo\nthree")
  assert(generated.user == "one\ntwo\nthree")
  vim.api.nvim_feedkeys(vim.keycode("question<CR>"), "t", false)
  tools.run("prompt", false)
  assert(generated.system == "prompt system" and generated.user == "question")
  local source_ok, source_err = pcall(tools.run, "invalid", false)
  assert(
    not source_ok and type(source_err) == "string" and source_err:match("invalid source unknown")
  )
  rawset(tools, "generate", original_generate)
  vim.api.nvim_set_current_buf(declarative_original)
  vim.api.nvim_buf_delete(declarative_buf, { force = true })

  tools.setup()
  assert(#tools.names() == 0)
  assert(not tools.get("custom"))
  local panel = tools.panel(" Test ")
  assert(vim.fn.maparg("?", "n", false, true).desc == "Help")
  assert(vim.fn.maparg("q", "n", false, true).desc == "Close")
  local footer = vim.tbl_map(function(part)
    return part[1]
  end, panel.opts.footer)
  assert(table.concat(footer):find("Help", 1, true))
  assert(table.concat(footer):find("Close", 1, true))
  assert(vim.wo[panel.win].winhighlight:find("FloatBorder:LumaResultBorder", 1, true))
  assert(vim.wo[panel.win].winhighlight:find("EndOfBuffer:LumaNormal", 1, true))
  local initial_width = vim.api.nvim_win_get_width(panel.win)
  local dynamic_title = " Review generated message · c commit staged changes · y copy message "
  panel:set_title(dynamic_title)
  assert(
    vim.api.nvim_win_get_width(panel.win) >= vim.api.nvim_strwidth(vim.trim(dynamic_title)) + 4
  )
  assert(vim.api.nvim_win_get_width(panel.win) > initial_width)
  panel:destroy()
  local initial_title = " Review generated script · r execute with Bash · y copy script "
  local titled_panel = tools.panel(initial_title, nil, { width = 36 })
  assert(
    vim.api.nvim_win_get_width(titled_panel.win)
      >= vim.api.nvim_strwidth(vim.trim(initial_title)) + 4
  )
  titled_panel:destroy()
  local small = tools._result_size("short")
  local large = tools._result_size(string.rep("x", 1000) .. "\n" .. string.rep("line\n", 100))
  assert(small.width == 36 and small.height == 6)
  assert(large.width <= math.floor(vim.o.columns * 0.8))
  assert(large.height <= math.floor(vim.o.lines * 0.8))
  local original = vim.api.nvim_get_current_buf()
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(scratch)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { "one", "two", "three" })
  local source_text = table.concat(vim.api.nvim_buf_get_lines(scratch, 0, -1, false), "\n")
  local clear = tools._spinner({ text = false, interval = 10 })
  local spinner_win
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local config = vim.api.nvim_win_get_config(win)
    if config.focusable == false and vim.api.nvim_win_get_buf(win) ~= scratch then
      spinner_win = win
      break
    end
  end
  assert(spinner_win and vim.api.nvim_win_is_valid(spinner_win))
  assert(vim.wo[spinner_win].winhighlight == "Normal:LumaLoading,FloatBorder:LumaLoadingBorder")
  assert(#vim.api.nvim_win_get_config(spinner_win).border == 8)
  assert(vim.api.nvim_win_get_config(spinner_win).focusable == false)
  assert(
    vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(spinner_win), 0, -1, false)[1] == "⠋"
  )
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.wait(30)
  assert(vim.api.nvim_win_get_config(spinner_win).relative ~= "")
  assert(table.concat(vim.api.nvim_buf_get_lines(scratch, 0, -1, false), "\n") == source_text)
  clear()
  assert(not vim.api.nvim_win_is_valid(spinner_win))
  local clear_text = tools._spinner({ text = "Generating", interval = 10 })
  spinner_win = nil
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local config = vim.api.nvim_win_get_config(win)
    if config.focusable == false and vim.api.nvim_win_get_buf(win) ~= scratch then
      spinner_win = win
    end
  end
  assert(spinner_win)
  assert(
    vim.api
      .nvim_buf_get_lines(vim.api.nvim_win_get_buf(spinner_win), 0, -1, false)[1]
      :match("Generating$")
  )
  clear_text()
  vim.api.nvim_set_current_buf(original)
  vim.api.nvim_buf_delete(scratch, { force = true })
  vim.fn.delete(history_dir, "rf")
end

local function test_tool_chat()
  local tool_chat = require("luma.tool_chat")
  local spec = { title = "Translator", system = "Translate", model = "only", history_max = 3 }
  local chat = tool_chat.open("translate", spec)
  assert(chat.model == "only")
  assert(chat.input:valid() and chat.output:valid())

  local original_select = vim.ui.select
  local luma = require("luma")
  local session = require("luma.session")
  luma.model("alternate")
  rawset(vim.ui, "select", function(items, opts, on_choice)
    assert(vim.deep_equal(items, { "alternate", "only" }))
    assert(opts.format_item(items[1]) == "alternate (current)")
    on_choice(nil, nil)
  end)
  luma.model()
  assert(session.current_model() == "alternate")
  rawset(vim.ui, "select", function(items, opts, on_choice)
    assert(vim.deep_equal(items, { "only", "alternate" }))
    assert(opts.format_item(items[1]) == "only (current)")
    on_choice(items[2], 2)
  end)
  chat.input.opts.actions.model(chat.input)
  assert(chat.model == "alternate" and session.current_model() == "alternate")
  chat.model = "only"
  vim.cmd("stopinsert")
  rawset(vim.ui, "select", original_select)
  for _, window in ipairs({ chat.output, chat.input }) do
    assert(vim.wo[window.win].winhighlight:find("EndOfBuffer:LumaNormal", 1, true))
  end
  assert(chat.output.opts.footer == nil)
  local help_count = 0
  for _, item in ipairs(chat.input.opts.footer or {}) do
    if item[1] == " Help " then
      help_count = help_count + 1
    end
  end
  assert(help_count == 1)
  local insert_mapping
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(chat.input.buf, "n")) do
    if mapping.lhs == "i" then
      insert_mapping = mapping
    end
  end
  assert(insert_mapping and insert_mapping.desc == "Insert")
  local output_lines = vim.api.nvim_buf_get_lines(chat.output.buf, 0, -1, false)
  assert(#output_lines == 1 and output_lines[1] == " ")
  local output_config = vim.api.nvim_win_get_config(chat.output.win)
  local input_config = vim.api.nvim_win_get_config(chat.input.win)
  local group_left = output_config.col
  local group_right = output_config.col + output_config.width + 2
  local group_top = output_config.row
  local group_bottom = input_config.row + input_config.height + 2
  assert(math.abs((group_left + group_right) / 2 - vim.o.columns / 2) <= 0.5)
  assert(math.abs((group_top + group_bottom) / 2 - vim.o.lines / 2) <= 0.5)
  local history = tool_chat._history_config(chat)
  assert(history.scope == "tool" and history.tool == "translate" and history.max == 3)
  local request = require("luma.request")
  local original_start = request.start
  rawset(request, "start", function()
    return {
      close = function() end,
      on_complete = function(_, callback)
        vim.schedule(function()
          callback("provider unavailable")
        end)
      end,
    }
  end)
  vim.api.nvim_buf_set_lines(chat.input.buf, 0, -1, false, { "retry me" })
  chat.input.opts.actions.submit(chat.input)
  vim.wait(50, function()
    return chat.error ~= nil
  end)
  rawset(request, "start", original_start)
  assert(chat.error == "provider unavailable")
  assert(chat.input:text() == "retry me")
  assert(chat.output:text() == "Error: provider unavailable")
  tool_chat.close("translate")
  assert(tool_chat._chats.translate == nil)
end

local function test_async_history_selection()
  local history = require("luma.history")
  local original_select, original_list, original_delete =
    vim.ui.select, history.list, history.delete
  local item = { id = "selected", model = "only", messages = {} }
  local callback
  local selections, deleted = 0, 0
  rawset(vim.ui, "select", function(_, _, on_choice)
    selections = selections + 1
    callback = on_choice
  end)
  rawset(history, "list", function()
    return { item }
  end)
  rawset(history, "delete", function(id, opts)
    assert(id == item.id and opts.scope == "tool" and opts.tool == "translate")
    deleted = deleted + 1
    return true
  end)
  local function choose(value)
    local on_choice = callback
    callback = nil
    on_choice(value)
  end
  local luma = require("luma")
  for stage = 1, 3 do
    local before = selections
    luma.history({ scope = "tool", tool = "translate" })
    if stage > 1 then
      choose(item)
    end
    if stage > 2 then
      choose("Delete")
    end
    choose(nil)
    assert(selections == before + stage and deleted == 0 and callback == nil)
  end
  luma.history({ scope = "all" })
  choose({ scope = "tool", tool = "translate" })
  choose(item)
  choose("Delete")
  assert(deleted == 0)
  choose("Delete")
  assert(deleted == 1 and callback == nil)

  local tool_chat = require("luma.tool_chat")
  local chat = tool_chat.open("translate", { system = "Translate", model = "only" })
  chat.input.opts.actions.delete_history(chat.input)
  choose(item)
  choose("Delete")
  assert(deleted == 2)
  chat.input.opts.actions.delete_history(chat.input)
  choose(item)
  tool_chat.close("translate")
  choose("Delete")
  assert(deleted == 2 and callback == nil)

  local ui_config = require("luma.config").get().ui
  local original_mode = ui_config.confirm
  local original_confirm = rawget(vim.fn, "confirm")
  ui_config.confirm = "confirm"
  for result = 0, 2 do
    rawset(vim.fn, "confirm", function(_, choices, default)
      assert(choices == "&Cancel\n&Delete" and default == 1)
      return result
    end)
    luma.history({ scope = "tool", tool = "translate" })
    choose(item)
    choose("Delete")
    assert(deleted == (result == 2 and 3 or 2) and callback == nil)
  end
  ui_config.confirm = original_mode
  rawset(vim.fn, "confirm", original_confirm)
  rawset(vim.ui, "select", original_select)
  rawset(history, "list", original_list)
  rawset(history, "delete", original_delete)
end

local function test_diff_layout()
  local source = vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_lines(source, 0, -1, false, { "before" })
  local existing = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    existing[win] = true
  end

  require("luma.diff").show("before", "after\n多行\n", {
    bufnr = source,
    start_line = 1,
    end_line = 1,
    start_col = 1,
    end_col = 6,
    changedtick = vim.api.nvim_buf_get_changedtick(source),
  })
  local panels = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not existing[win] then
      panels[#panels + 1] = win
    end
  end
  assert(#panels == 2)
  for _, win in ipairs(panels) do
    assert(vim.wo[win].winhighlight:find("EndOfBuffer:LumaNormal", 1, true))
  end
  table.sort(panels, function(a, b)
    return vim.api.nvim_win_get_config(a).col < vim.api.nvim_win_get_config(b).col
  end)
  local left = vim.api.nvim_win_get_config(panels[1])
  local right = vim.api.nvim_win_get_config(panels[2])
  local gap = right.col - (left.col + left.width + 2)
  assert(gap >= 0 and gap <= 1)
  vim.api.nvim_win_call(panels[2], function()
    vim.fn.maparg("y", "n", false, true).callback()
  end)
  assert(
    vim.deep_equal(vim.api.nvim_buf_get_lines(source, 0, -1, false), { "after", "多行", "" })
  )
  assert(not vim.api.nvim_win_is_valid(panels[1]))
  assert(not vim.api.nvim_win_is_valid(panels[2]))
  vim.api.nvim_buf_delete(source, { force = true })
end

local function test_reasoning_session()
  local config = require("luma.config")
  local dir = vim.fn.tempname()
  config.setup({
    model = "think-test",
    models = { { name = "think-test", backend = "llama.cpp", model = "test", stream = true } },
    history = { path = dir },
  })
  local original_system = vim.system
  local output, complete, bodies
  bodies = {}
  rawset(vim, "system", function(_, opts, callback)
    bodies[#bodies + 1] = vim.json.decode(opts.stdin)
    output, complete = opts.stdout, callback
    return { kill = function() end }
  end)
  local session = require("luma.session")
  local ui = require("luma.ui")
  ui.open()
  session.new()
  session.submit("first")
  assert(vim.wait(100, function()
    return output ~= nil
  end))
  local initial = table.concat(vim.api.nvim_buf_get_lines(ui.output.buf, 0, -1, false), "\n")
  assert(initial:find(" You\n\nfirst\n\n󰚩 Assistant", 1, true))
  output(nil, 'data: {"choices":[{"delta":{"reasoning_content":"private"}}]}\n\n')
  output(nil, 'data: {"choices":[{"delta":{"reasoning_content":" thought\\nsecond"}}]}\n\n')
  output(nil, 'data: {"choices":[{"delta":{"reasoning_content":" line"}}]}\n\n')
  assert(session.reasoning == "private thought\nsecond line" and session.pending == "")
  local thinking = table.concat(vim.api.nvim_buf_get_lines(ui.output.buf, 0, -1, false), "\n")
  assert(thinking:find("󰔟 Thinking\n\n> private thought\n> second line", 1, true), thinking)
  output(nil, 'data: {"choices":[{"delta":{"content":"answer"}}]}\n\n')
  output(nil, "data: [DONE]\n\n")
  complete({ code = 0, stderr = "" })
  assert(vim.wait(100, function()
    return session.status == "idle"
  end))
  local lines = table.concat(vim.api.nvim_buf_get_lines(ui.output.buf, 0, -1, false), "\n")
  assert(lines:find("󰔟 Thinking\n\n> private thought\n> second line", 1, true))
  assert(lines:find("󰚩 Assistant\n\nanswer", 1, true))
  assert(session.messages[#session.messages].content == "answer")
  local saved = require("luma.history").list({ path = dir })[1]
  assert(saved.messages[#saved.messages].content == "answer")
  output = nil
  session.submit("second")
  assert(vim.wait(100, function()
    return output ~= nil
  end))
  assert(session.reasoning == "" and bodies[2].messages[#bodies[2].messages].content == "second")
  assert(bodies[2].messages[#bodies[2].messages - 1].content == "answer")
  assert(output)
  local long_answer = string.rep("done\n", 400)
  output(
    nil,
    "data: " .. vim.json.encode({ choices = { { delta = { content = long_answer } } } }) .. "\n\n"
  )
  local streaming = table.concat(vim.api.nvim_buf_get_lines(ui.output.buf, 0, -1, false), "\n")
  assert(streaming:find(" You\n\nsecond\n\n󰚩 Assistant\n\n" .. long_answer, 1, true))
  output(nil, "data: [DONE]\n\n")
  complete({ code = 0, stderr = "" })
  assert(vim.wait(100, function()
    return session.status == "idle"
  end))
  assert(session.messages[#session.messages].content == long_answer)
  local finished = table.concat(vim.api.nvim_buf_get_lines(ui.output.buf, 0, -1, false), "\n")
  assert(finished:find(" You\n\nsecond\n\n󰚩 Assistant\n\n" .. long_answer, 1, true))
  ui.destroy()
  rawset(vim, "system", original_system)
  vim.fn.delete(dir, "rf")
end

local function test_chat_think_toggle()
  local config = require("luma.config")
  local dir = vim.fn.tempname()
  config.setup({
    history = { path = dir },
    model = "local",
    models = {
      { name = "local", backend = "llama.cpp", model = "test", think = false },
      { name = "other", backend = "ollama", model = "test", think = true },
      { name = "cloud", backend = "openai", model = "test" },
    },
  })
  local original_system, original_notify = vim.system, vim.notify
  local bodies, output, complete = {}, nil, nil
  rawset(vim, "notify", function() end)
  rawset(vim, "system", function(_, opts, callback)
    bodies[#bodies + 1] = vim.json.decode(opts.stdin)
    output, complete = opts.stdout, callback
    return { kill = function() end }
  end)
  local session = require("luma.session")
  local ui = require("luma.ui")
  ui.open()
  session.new()
  assert(ui.output.opts.title:find("think off", 1, true))
  session.toggle_think()
  assert(ui.output.opts.title:find("think on", 1, true))
  assert(config.model("local").think == false)
  session.submit("first")
  assert(vim.wait(100, function()
    return output ~= nil
  end))
  assert(bodies[1].chat_template_kwargs.enable_thinking == true)
  session.toggle_think()
  assert(session.think_overrides["local"] == true)
  assert(output and complete)
  output(nil, 'data: {"choices":[{"delta":{"content":"ok"}}]}\n\n')
  output(nil, "data: [DONE]\n\n")
  complete({ code = 0, stderr = "" })
  assert(vim.wait(100, function()
    return session.status == "idle"
  end))
  session.toggle_think()
  session.submit("second")
  assert(vim.wait(100, function()
    return #bodies == 2
  end))
  assert(bodies[2].chat_template_kwargs.enable_thinking == false)
  session.cancel()
  session.set_model("other")
  assert(ui.output.opts.title:find("think on", 1, true))
  session.toggle_think()
  session.submit("third")
  assert(vim.wait(100, function()
    return #bodies == 3
  end))
  assert(bodies[3].think == false and bodies[3].chat_template_kwargs == nil)
  session.cancel()
  session.set_model("local")
  assert(ui.output.opts.title:find("think off", 1, true))
  session.set_model("cloud")
  session.toggle_think()
  assert(session.think_overrides.cloud == nil)
  session.new()
  assert(session.think_overrides["local"] == nil and session.think_overrides.other == nil)
  ui.destroy()
  rawset(vim, "system", original_system)
  rawset(vim, "notify", original_notify)
  vim.fn.delete(dir, "rf")
end

local function test_async_session()
  local config = require("luma.config")
  local dir = vim.fn.tempname()
  config.setup({
    model = "async-test",
    models = { { name = "async-test", backend = "ollama", model = "tiny", stream = true } },
    web_search = { api_key = "test-key" },
    history = { path = dir },
  })
  local original_system, original_net = vim.system, vim.net.request
  local web_callback, process_callback, output
  local web_closes, process_closes = 0, 0
  rawset(vim.net, "request", function(_, _, _, callback)
    web_callback = callback
    return {
      close = function(_, done)
        web_closes = web_closes + 1
        if done then
          done()
        end
      end,
    }
  end)
  rawset(vim, "system", function(_, opts, callback)
    output, process_callback = opts.stdout, callback
    return {
      close = function(_, done)
        process_closes = process_closes + 1
        if done then
          done()
        end
      end,
    }
  end)
  local session = require("luma.session")
  local ui = require("luma.ui")
  ui.open()
  session.new()
  session.submit("@web_search query")
  assert(vim.wait(100, function()
    return web_callback ~= nil
  end) and session.status == "requesting" and session.request)
  session.cancel()
  web_callback(nil, { body = '{"answer":"late"}' })
  assert(web_closes == 1 and #session.messages <= 1 and session.status == "idle")

  web_callback = nil
  session.submit("@web_search query")
  assert(vim.wait(100, function()
    return web_callback ~= nil
  end))
  assert(web_callback)
  web_callback(nil, { body = '{"answer":"answer"}' })
  assert(vim.wait(100, function()
    return process_callback ~= nil
  end))
  assert(session.messages[#session.messages].content:find("answer", 1, true))
  output(nil, '{"message":{"content":"ok"},"done":false}\n')
  output(nil, '{"message":{"content":""},"done":true}\n')
  process_callback({ code = 0, stderr = "" })
  assert(vim.wait(100, function()
    return session.status == "idle"
  end))
  assert(session.messages[#session.messages].content == "ok")
  assert(#require("luma.history").list({ path = dir }) == 1)

  process_callback = nil
  session.resend()
  assert(vim.wait(100, function()
    return process_callback ~= nil
  end))
  output(nil, '{"message":{"content":"late"},"done":false}\n')
  session.cancel()
  assert(
    process_closes == 2 and session.status == "idle",
    vim.inspect({ process_closes, session.status })
  )
  assert(process_callback)
  process_callback({ code = 0, stderr = "" })
  assert(session.messages[#session.messages].role == "user")
  ui.destroy()
  rawset(vim, "system", original_system)
  rawset(vim.net, "request", original_net)
  vim.fn.delete(dir, "rf")
end

local function test_window_lifecycle()
  local Win = require("win")
  assert(type(require("animate")) == "table")
  Win.setup({ win = { enter = false, backdrop = false } })
  package.loaded["luma.config"] = nil
  package.loaded["luma.ui"] = nil
  package.loaded["luma.session"] = nil
  package.loaded["luma.models"] = nil
  require("luma.config").setup({
    model = "test",
    models = { { name = "test", backend = "ollama", model = "test" } },
    ui = { position = "float", width = 0.7, height = 0.7 },
  })
  require("luma.session").new()
  local source_win = vim.api.nvim_get_current_win()
  vim.wo[source_win].cursorline = true
  local ui = require("luma.ui")
  ui.open()
  assert(not vim.wo[source_win].cursorline)
  assert(ui.valid() and ui.output:valid() and ui.input:valid())
  assert(vim.bo[ui.output.buf].filetype == "markdown")
  assert(vim.bo[ui.input.buf].filetype ~= "markdown")
  assert(ui.models:valid() and ui.history:valid())
  assert(vim.fn.maparg("t", "n", false, true).desc == "Toggle thinking")
  for _, window in ipairs({ ui.output, ui.input, ui.models, ui.history }) do
    assert(vim.wo[window.win].winhighlight:find("EndOfBuffer:LumaNormal", 1, true))
  end
  assert(vim.wo[ui.output.win].winhighlight:find("FloatBorder:LumaBorder", 1, true))
  assert(vim.wo[ui.input.win].winhighlight:find("FloatTitle:LumaTitle", 1, true))
  assert(require("luma.config").get().ui.start_insert)
  assert(vim.api.nvim_get_current_win() == ui.input.win)
  assert(vim.bo[ui.input.buf].completefunc == ui.complete)
  assert(#vim.api.nvim_get_autocmds({ event = "TextChangedI", buffer = ui.input.buf }) == 0)
  vim.api.nvim_buf_set_lines(ui.input.buf, 0, -1, false, { "/b" })
  vim.api.nvim_win_set_cursor(ui.input.win, { 1, 2 })
  assert(ui.complete(1, "") == 0)
  assert(vim.deep_equal(ui.complete(0, "/b"), { "/buffer" }))
  vim.api.nvim_buf_set_lines(ui.input.buf, 0, -1, false, { "" })
  ui.models:focus()
  assert(vim.fn.maparg("h", "n", false, true).desc == "History")
  assert(vim.fn.maparg("o", "n", false, true).desc == "Chat")
  ui.input:focus()
  ui.input.opts.actions.models(ui.input)
  assert(vim.api.nvim_get_current_win() == ui.models.win)
  ui.models.opts.actions.history(ui.models)
  assert(vim.api.nvim_get_current_win() == ui.history.win)
  ui.history.opts.actions.output(ui.history)
  assert(vim.api.nvim_get_current_win() == ui.output.win)
  ui.output.opts.actions.input(ui.output)
  assert(vim.api.nvim_get_current_win() == ui.input.win)
  vim.cmd("stopinsert")
  local output_config = vim.api.nvim_win_get_config(ui.output.win)
  local input_config = vim.api.nvim_win_get_config(ui.input.win)
  local models_config = vim.api.nvim_win_get_config(ui.models.win)
  local history_config = vim.api.nvim_win_get_config(ui.history.win)
  assert(
    output_config.border and input_config.border and models_config.border and history_config.border
  )
  assert(input_config.row == output_config.row + output_config.height + 2)
  assert(models_config.col == output_config.col + output_config.width + 2)
  assert(history_config.row == models_config.row + models_config.height + 2)
  assert(vim.api.nvim_buf_get_lines(ui.models.buf, 0, 1, false)[1] == "● test")
  local output_help = vim.fn.maparg("?", "n", false, true)
  assert(output_help.buffer == 1 and output_help.desc == "Help")
  ui.input:focus()
  local input_help = vim.fn.maparg("?", "n", false, true)
  assert(input_help.buffer == 1 and input_help.desc == "Help")
  ui.input.opts.actions.help(ui.input)
  local help_win
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "win_help" then
      help_win = win
    end
  end
  assert(help_win)
  local help_config = vim.api.nvim_win_get_config(help_win)
  assert(help_config.border and help_config.row and help_config.col)
  ui.input.opts.actions.help(ui.input)
  assert(not vim.api.nvim_win_is_valid(help_win))
  local output_buf = assert(ui.output.buf)
  local input_buf = assert(ui.input.buf)
  local models_buf = assert(ui.models.buf)
  local history_buf = assert(ui.history.buf)
  ui.history:focus()
  assert(vim.fn.maparg("q", "n", false, true).desc == "Close chat")
  ui.history.opts.actions.close(ui.history)
  assert(vim.wo[source_win].cursorline)
  assert(not ui.valid())
  assert(vim.api.nvim_buf_is_valid(output_buf) and vim.api.nvim_buf_is_valid(input_buf))
  ui.open()
  assert(not vim.wo[source_win].cursorline)
  assert(ui.valid() and ui.output.buf == output_buf and ui.input.buf == input_buf)
  assert(ui.models.buf == models_buf and ui.history.buf == history_buf)
  vim.api.nvim_win_close(ui.input.win, true)
  assert(vim.wait(1000, function()
    return not ui.output:valid() and not ui.models:valid() and not ui.history:valid()
  end))
  assert(vim.wo[source_win].cursorline)
  ui.open()
  assert(ui.valid())
  ui.set_input("translate this\n多行\n")
  assert(ui.input_text() == "translate this\n多行\n")
  ui.clear_input()
  assert(ui.input_text() == "")
  ui.render({ " You", "", "# hello", "", "󰚩 Assistant", "", "" }, " Test… ", true)
  local highlights =
    vim.api.nvim_buf_get_extmarks(ui.output.buf, vim.api.nvim_get_namespaces().luma, 0, -1, {
      details = true,
    })
  assert(#highlights == 2)
  assert(highlights[1][4].hl_group == "LumaUser")
  assert(highlights[2][4].hl_group == "LumaAssistant")
  ui.render_stream("one", " Test… ")
  ui.render_stream("\ntwo", " Test… ")
  assert(ui.output:text() == " You\n\n# hello\n\n󰚩 Assistant\n\none\ntwo")
  for _ = 1, 1000 do
    ui.render_stream("x", " Test… ")
  end
  assert(ui.output:text():sub(-1000) == string.rep("x", 1000))
  ui.render({ "hello", "world" }, " Test ")
  assert(ui.output:text() == "hello\nworld")
  ui.render(vim.fn.map(vim.fn.range(1, 30), "'line ' .. v:val"), " Test ")
  vim.api.nvim_win_set_cursor(ui.output.win, { 1, 0 })
  ui.render(vim.fn.map(vim.fn.range(1, 31), "'line ' .. v:val"), " Test ", true)
  assert(vim.api.nvim_win_get_cursor(ui.output.win)[1] == 1)
  vim.api.nvim_win_set_cursor(ui.output.win, { 31, 0 })
  ui.render(vim.fn.map(vim.fn.range(1, 32), "'line ' .. v:val"), " Test ", true)
  assert(vim.api.nvim_win_get_cursor(ui.output.win)[1] == 32)
  ui.destroy()
  assert(vim.wo[source_win].cursorline)
  assert(not vim.api.nvim_buf_is_valid(output_buf) and not vim.api.nvim_buf_is_valid(input_buf))
  assert(not vim.api.nvim_buf_is_valid(models_buf) and not vim.api.nvim_buf_is_valid(history_buf))
end

local function test()
  test_config()
  test_openai_parser()
  test_openai_json_fallback()
  test_reasoning_response()
  test_non_stream_reasoning_request()
  test_llama_cpp_request()
  test_ollama_parser()
  test_ollama_think_option()
  test_empty_response()
  test_reasoning_only_debug()
  test_stream_response_debug_shape()
  test_large_request_body_uses_stdin()
  test_api_key_callback()
  test_request_cancellation()
  test_web_search()
  test_visual_selection()
  test_context_completion()
  test_history()
  test_tools_registry()
  test_tool_chat()
  test_async_history_selection()
  test_diff_layout()
  test_window_lifecycle()
  test_reasoning_session()
  test_chat_think_toggle()
  test_async_session()
end

local ok, err = xpcall(test, debug.traceback)
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("luma.nvim smoke tests passed")
vim.cmd("qa!")
