# Providers and API keys

Luma supports OpenAI-compatible chat-completion endpoints, Ollama chat, and llama.cpp.

Provider URLs, model names, and account limits change. Check the provider's own documentation when a request fails or a model is removed.

## API keys

Use an environment variable name in configuration:

```sh
export PROVIDER_API_KEY="..."
```

```lua
api_key = "PROVIDER_API_KEY"
```

Luma reads the environment variable when a request starts. `api_key` may also be a literal string or a function:

```lua
api_key = function()
  return vim.env.PROVIDER_API_KEY
end
```

Do not commit keys or print them in logs.

## OpenAI-compatible providers

Use this template for a provider that implements the OpenAI chat-completions API:

```lua
models = {
  provider = {
    backend = "openai",
    model = "provider/model-name",
    url = "https://provider.example/v1/chat/completions",
    api_key = "PROVIDER_API_KEY",
  },
}
```

The URL must point to the chat-completions endpoint, not only the provider's `/v1` base URL.

### OpenRouter example

```lua
models = {
  openrouter = {
    backend = "openai",
    model = "openai/gpt-4o-mini",
    url = "https://openrouter.ai/api/v1/chat/completions",
    api_key = "OPENROUTER_API_KEY",
  },
}
```

### Custom headers

Some providers require extra headers:

```lua
headers = {
  "HTTP-Referer: https://example.com",
  "X-Title: Neovim",
}
```

Luma adds the JSON content type and bearer authorization header automatically when an API key is configured.

## Ollama

```lua
models = {
  qwen = {
    backend = "ollama",
    model = "qwen2.5-coder:7b",
    url = "http://127.0.0.1:11434/api/chat",
  },
}
```

Ollama does not need an API key. Start Ollama and install the selected model before sending a request.

## llama.cpp

```lua
models = {
  codegemma = {
    backend = "llama.cpp",
    model = "bartowski/codegemma-2b-GGUF:Q6_K",
    url = "http://127.0.0.1:12312/v1/chat/completions",
    think = true,
  },
}
```

`think = true` sends `chat_template_kwargs = { enable_thinking = true }` in the request body; `think = false` explicitly disables thinking. Omitting `think` leaves the server default unchanged. This requires a llama.cpp chat template that supports the parameter; Ollama continues to use its own `think` field. Press `t` in the main Chat to toggle thinking for the current model temporarily.

llama.cpp uses the OpenAI-compatible Chat Completions endpoint for streaming and non-streaming requests. The default URL is `http://127.0.0.1:8080/v1/chat/completions`; set the full `url` if the server uses another port. Local servers usually need no API key; configure `api_key` to send a Bearer token if authentication is enabled. The `model` must match an ID returned by the server's `/v1/models` endpoint. Requests set `<|im_end|>`, `<|im_start|>`, and `<|file_separator|>` as stop sequences to prevent the model from generating subsequent chat turns. Models using other chat templates may require corresponding stop rules on the llama.cpp server.

## Multiple models

```lua
require("luma").setup({
  model = "cloud",
  models = {
    cloud = {
      backend = "openai",
      model = "provider/model-name",
      url = "https://provider.example/v1/chat/completions",
      api_key = "PROVIDER_API_KEY",
    },
    local_model = {
      backend = "ollama",
      model = "qwen2.5-coder:7b",
      url = "http://127.0.0.1:11434/api/chat",
    },
  },
})
```

Use `:LumaModel` to switch models.

## Troubleshooting

- **Unknown model**: `model` does not match a key in `models`.
- **Missing API key**: the configured environment variable is unset or empty.
- **HTTP error**: verify the full endpoint, model name, account access, and provider status.
- **Timeout**: increase the global or per-model `timeout`.
- **Ollama connection failure**: confirm the server is running and the URL uses `/api/chat`.
- **llama.cpp connection failure**: confirm the server port and full `/v1/chat/completions` URL, and check the model ID through `/v1/models`.

Enable `debug = true` to log request lifecycle details, answer/reasoning byte counts, finish reason, and completion tokens. If an empty answer has `reasoning_bytes > 0` and `finish_reason=length`, generation ran out of tokens during thinking; increase `max_tokens`. Debug output does not include keys, prompts, raw response text, or generated content.
