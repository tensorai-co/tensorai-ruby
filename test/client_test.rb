# frozen_string_literal: true

require "minitest/autorun"
require "socket"
require "tensorai"

class ClientTest < Minitest::Test
  TEXT = {type: "output_text", text: "Hello 🌊", annotations: [], logprobs: []}.freeze
  MESSAGE = {id: "msg_1", type: "message", status: "completed", role: "assistant", content: [TEXT]}.freeze
  USAGE = {input_tokens: 5, input_tokens_details: {cached_tokens: 0}, output_tokens: 7, output_tokens_details: {reasoning_tokens: 3}, total_tokens: 12}.freeze
  FAILED = {id: "r", object: "response", created_at: 1, status: "failed", model: "m", output: [], error: {code: "server_error", message: "Broke."}}.freeze
  QUESTION = {model: "m", input: "Hello"}.freeze

  def setup
    @env = ENV.to_h
    # Someone who also uses OpenAI has these set. None may ever be sent.
    %w[API_KEY ORG_ID PROJECT_ID CUSTOM_HEADERS].each { |name| ENV["OPENAI_#{name}"] = "X-Secret: theirs" }
    ENV["OPENAI_BASE_URL"] = "http://127.0.0.1:1/theirs"
    ENV["TENSORAI_API_KEY"] = "test-key"
    @server = TCPServer.new("127.0.0.1", 0)
    ENV["TENSORAI_BASE_URL"] = @address = "http://127.0.0.1:#{@server.addr[1]}"
    @sent = []
    @thread = Thread.new { loop { answer(@server.accept) } }
  end

  def teardown
    @thread.kill
    @server.close
    ENV.replace(@env)
  end

  # Answers each request with the next reply (the last one repeats) and records what was sent.
  def answer(socket)
    line = socket.gets or return
    headers = {}
    while (header = socket.gets.chomp) != ""
      name, value = header.split(": ", 2)
      headers[name.downcase] = value
    end
    body = socket.read(headers["content-length"].to_i)
    status, text = @replies[[@sent.size, @replies.size - 1].min]
    @sent << {line: line.split[0, 2].join(" "), headers:, body: body.empty? ? nil : JSON.parse(body)}
    socket.write("HTTP/1.1 #{status} X\r\nRetry-After: 0\r\nConnection: close\r\n\r\n")
    text.each_byte { |byte| socket.write(byte.chr) } # One byte at a time, as a slow network might.
  rescue SystemCallError
    nil # The client had enough.
  ensure
    socket.close
  end

  def reply(*replies)
    @sent.clear
    @replies = replies.map { |reply| reply.is_a?(Array) ? reply : [200, reply] }
  end

  def response(*output, **changes)
    {id: "resp_1", object: "response", created_at: 1, status: "completed", model: "m", error: nil, incomplete_details: nil, output:, usage: USAGE, **changes}
  end

  def event(type, **fields) = "data: #{JSON.generate({type:, sequence_number: 1, **fields})}\n\n"
  def delta(text) = event("response.output_text.delta", item_id: "msg_1", output_index: 0, content_index: 0, delta: text)
  def ask(**changes) = TensorAI::Client.new.responses.create(**QUESTION, **changes)

  def fails(code, words = //, &block)
    error = assert_raises(TensorAI::Error, &block)
    code.nil? ? assert_nil(error.code) : assert_equal(code, error.code)
    assert_match(words, error.message)
    error
  end

  def test_answer
    reply(JSON.generate(response({id: "rs_1", type: "reasoning", summary: [], content: [{type: "reasoning_text", text: "Hmm"}]}, MESSAGE)))
    answer = ask(reasoning: {effort: "high"}, extra_body: {top_k: 5})
    assert_equal("Hello 🌊", answer.output_text)
    assert_equal("Hmm", answer.output[0].content[0].text)
    assert_equal(3, answer.usage.output_tokens_details.reasoning_tokens)
    assert_nil(answer.error)
    assert_raises(NoMethodError) { answer.outptu }

    sent = @sent[0]
    assert_equal("POST /v1/responses", sent[:line])
    assert_equal("Bearer test-key", sent[:headers]["authorization"])
    assert_equal("tensorai-ruby/#{TensorAI::VERSION}", sent[:headers]["user-agent"])
    assert_equal({"model" => "m", "input" => "Hello", "reasoning" => {"effort" => "high"}, "top_k" => 5}, sent[:body])
    refute(sent[:headers].any? { |name, value| name.start_with?("openai") || value.include?("theirs") })
    refute_includes(TensorAI::Client.new.inspect, "test-key")
  end

  def test_stream
    odd = event("response.new_kind", delta: {a: 1})
    reply(": keep-alive\n\nevent: x\r\n" + delta("Hello ") + delta("🌊") + odd + event("response.completed", response: response(MESSAGE)))
    text = +""
    TensorAI::Client.new.responses.stream(**QUESTION) { |event| text << event.delta if event.type == "response.output_text.delta" }
    assert_equal("Hello 🌊", text)
    assert_equal(true, @sent[0][:body]["stream"])
    events = TensorAI::Client.new.responses.stream(**QUESTION)
    assert_equal("Hello ", events.next.delta)
    assert_equal("Hello 🌊", events.to_a.last.response.output_text)
  end

  # vLLM and llama.cpp leave these details out.
  def test_local_engines
    start = {type: "response.created", response: {id: "r", object: "response", status: "in_progress"}}
    text = {**TEXT, logprobs: nil}
    finish = {type: "response.completed", response: response({**MESSAGE, content: [text]}, usage: USAGE.except(:output_tokens_details))}
    reply([start, finish].map { |event| "data: #{JSON.generate(event)}\n\n" }.join)
    assert_equal(["", "Hello 🌊"], TensorAI::Client.new.responses.stream(**QUESTION).map { |event| event.response.output_text })
  end

  def test_function_call
    call = {id: "fc_1", type: "function_call", status: "completed", call_id: "call_1", name: "get_weather", arguments: '{"city":"Paris"}', their_own: 1}
    reply(JSON.generate(response(call)), JSON.generate(response(MESSAGE)))
    question = {role: "user", content: "Weather?"}
    answer = ask(input: [question], tools: [{type: "function", name: "get_weather", parameters: {}, strict: true}])
    assert_equal({"city" => "Paris"}, JSON.parse(answer.output[0].arguments))
    result = {type: "function_call_output", call_id: "call_1", output: "Sunny"}
    ask(input: [question, *answer.output, result])
    assert_equal(JSON.parse(JSON.generate([question, call, result])), @sent[1][:body]["input"])
  end

  def test_web_search
    source = {type: "url_citation", start_index: 0, end_index: 4, url: "https://nasa.gov", title: "NASA"}
    search = {id: "ws_1", type: "web_search_call", status: "completed", action: {type: "search"}}
    reply(JSON.generate(response(search, {type: "a_new_kind", status: 7}, {**MESSAGE, content: [{**TEXT, annotations: [source]}]})))
    assert_equal("https://nasa.gov", ask(tools: [{type: "web_search"}]).output[2].content[0].annotations[0].url)
  end

  def test_chat
    call = {id: "call_1", type: "function", function: {name: "f", arguments: "{}"}}
    head = {id: "chat_1", created: 1, model: "m"}
    whole = {**head, object: "chat.completion", choices: [{index: 0, message: {role: "assistant", content: nil, tool_calls: [call]}, logprobs: nil, finish_reason: "tool_calls"}]}
    chunks = ["Hello", " 🌊"].map { |text| "data: #{JSON.generate({**head, object: "chat.completion.chunk", choices: [{index: 0, delta: {content: text}, finish_reason: nil}]})}\n\n" }
    reply(JSON.generate(whole), "#{chunks.join}data: [DONE]\n\n")
    completions = TensorAI::Client.new.chat.completions
    ask = {model: "m", messages: [{role: "user", content: "Hello"}]}
    assert_equal("f", completions.create(**ask).choices[0].message.tool_calls[0].function.name)
    assert_equal("POST /v1/chat/completions", @sent[0][:line])
    assert_equal("Hello 🌊", completions.stream(**ask).map { |chunk| chunk.choices[0].delta.content }.join)
  end

  def test_models
    model = {id: "a/b", object: "model", created: 1, owned_by: "us"}
    reply(JSON.generate({object: "list", data: [model]}), JSON.generate(model))
    models = TensorAI::Client.new.models
    assert_equal("a/b", models.list[0].id)
    assert_equal("us", models.get("a/b").owned_by)
    assert_equal("GET /v1/models/a%2Fb", @sent[1][:line])
  end

  def test_retries
    busy = [429, '{"error":{"message":"Slow down.","type":"x","code":"rate_limit_exceeded","param":null}}']
    reply(busy, [503, "oops"], JSON.generate(response(MESSAGE)))
    assert_equal("Hello 🌊", ask.output_text)
    assert_equal(3, @sent.size)
    reply(busy)
    assert_equal(429, fails("rate_limit_exceeded", /Slow down/) { ask }.status)
    assert_equal(3, @sent.size)
  end

  def test_errors
    reply([400, '{"error":{"message":"Bad.","type":"x","code":"invalid_value","param":"input"}}'])
    assert_equal("input", fails("invalid_value", /Bad.*400/) { TensorAI::Client.new.responses.stream(**QUESTION) {} }.param)
    assert_equal(1, @sent.size)
    reply([404, "page not found"])
    fails(nil, /page not found.*404/) { ask }
    fails("connection_failed") { TensorAI::Client.new(base_url: "http://127.0.0.1:1", max_retries: 0).models.list }
    silent = TCPServer.new("127.0.0.1", 0)
    fails("timeout") { TensorAI::Client.new(base_url: "http://127.0.0.1:#{silent.addr[1]}", timeout: 0.03).models.list }
    reply(delta("Hello"))
    assert_raises(Errno::EPIPE) { TensorAI::Client.new.responses.stream(**QUESTION) { raise Errno::EPIPE } } # The block's own errors stay as they are.
  end

  # Whatever breaks the spec is an error, and never an empty answer.
  def test_broken_answers
    {
      "<html>" => "it isn't JSON",
      "[]" => "the answer should be an object",
      response({**MESSAGE, content: [TEXT.except(:text)]}) => "output[0].content[0].text is missing",
      response({**MESSAGE, content: [{**TEXT, text: 7}]}) => "output[0].content[0].text should be text",
      response(usage: {**USAGE, total_tokens: "12"}) => "usage.total_tokens should be a number",
      response.except(:output) => "output is missing"
    }.each do |body, problem|
      reply(body.is_a?(String) ? body : JSON.generate(body))
      fails("invalid_response", /specification: #{Regexp.escape(problem)}\./) { ask }
    end
    reply(JSON.generate(FAILED))
    fails("server_error", /Broke/) { ask }
  end

  def test_broken_streams
    {
      "" => "stream_ended",
      event("response.failed", response: FAILED) => "server_error",
      event("error", code: "x", message: "Broke.", param: nil) => "x",
      %(data: {"error":{"message":"Broke.","code":"y"}}\n\n) => "y",
      event("response.output_text.delta") => "invalid_response"
    }.each do |finish, code|
      reply(delta("Hel") + finish)
      text = +""
      fails(code) { TensorAI::Client.new.responses.stream(**QUESTION) { |event| text << event.delta if event.type.end_with?("delta") } }
      assert_equal("Hel", text)
    end
  end

  def test_address
    ENV.delete("TENSORAI_API_KEY")
    {"" => "/v1/models", "/" => "/v1/models", "/v1/" => "/v1/models", "/my/api" => "/my/api/models"}.each do |path, want|
      ENV["TENSORAI_BASE_URL"] = @address + path
      reply('{"object":"list","data":[]}')
      TensorAI::Client.new.models.list
      assert_equal("GET #{want}", @sent[0][:line])
      refute_includes(@sent[0][:headers], "authorization") # A local engine needs no key.
    end
    fails("invalid_base_url", /localhost:8000/) { TensorAI::Client.new(base_url: "localhost:8000") }
    ENV.delete("TENSORAI_BASE_URL")
    fails("no_api_key", /TENSORAI_API_KEY/) { TensorAI::Client.new }
  end
end
