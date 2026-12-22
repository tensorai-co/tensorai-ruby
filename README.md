# TensorAI Ruby

The Ruby library for the [TensorAI](https://tensorai.co) API. It also works with your own server, or an engine on your computer.

> **Coming soon.** The TensorAI API isn't open yet, and this library isn't on RubyGems yet. Until then, you can use a copy of this repo with any other server.

```bash
gem install tensorai
```

Get a key from your TensorAI dashboard, then set it:

```bash
export TENSORAI_API_KEY="your-key"
```

## Ask a question

```ruby
require "tensorai"

client = TensorAI::Client.new

response = client.responses.create(model: "qwen3.5-9b", input: "Write a haiku about the sea.")
puts response.output_text
```

## Stream the answer

```ruby
client.responses.stream(model: "qwen3.5-9b", input: "Tell me a story.") do |event|
  print event.delta if event.type == "response.output_text.delta"
end
```

## Use any server

The API follows the OpenAI API specification, and so do engines such as [vLLM](https://docs.vllm.ai) and [llama.cpp](https://github.com/ggml-org/llama.cpp). Give the client an address, with any domain and port:

```ruby
client = TensorAI::Client.new(base_url: "http://localhost:8000/v1")
```

Or set `TENSORAI_BASE_URL`. A local engine needs no key. If you've set one, it's sent to that address, so only use servers you trust.

## What works

- **Responses**, with streaming, thinking, function calling, JSON and web search
- **Chat completions**, with streaming, thinking, function calling and JSON
- **The model list**

Failed requests give `TensorAI::Error`, with a `status` and a `code`. An answer that breaks the specification is an error too, so you never get half of one. You can also change `timeout`, `max_retries` and `headers`, and send options that only your server has with `extra_body`. The [docs](https://tensorai.co/docs) cover the rest.

It needs Ruby 3.3 or newer. It uses no other gems. It's TensorAI's own library, not a fork of OpenAI's, and it never reads your `OPENAI_` settings.

## Test

```bash
bundle install
bundle exec ruby -Ilib test/client_test.rb
```

To test against a real model, start one with vLLM. This needs Linux and an NVIDIA GPU:

```bash
pip install vllm
vllm serve Qwen/Qwen3.5-2B --max-model-len 8192 --reasoning-parser qwen3 --enable-auto-tool-choice --tool-call-parser qwen3_xml
```

On other computers, use llama.cpp:

```bash
llama-server -hf unsloth/Qwen3.5-2B-GGUF --port 8000 --jinja --ctx-size 32768 --reasoning-budget 400
```

Then, in another terminal:

```bash
TENSORAI_BASE_URL=http://localhost:8000/v1 bundle exec ruby -Ilib test/e2e_test.rb
```

## License

MIT
