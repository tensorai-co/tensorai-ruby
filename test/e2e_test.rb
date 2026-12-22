# frozen_string_literal: true

# These talk to a real server, such as vLLM. The README shows how to start one:
#
#   TENSORAI_BASE_URL=http://localhost:8000/v1 ruby -Ilib test/e2e_test.rb
require "minitest/autorun"
require "tensorai"

class EndToEndTest < Minitest::Test
  CITY = {type: "object", properties: {city: {type: "string"}}, required: ["city"], additionalProperties: false}.freeze

  def setup
    skip "set TENSORAI_BASE_URL to run these" unless ENV["TENSORAI_BASE_URL"]
    @client = TensorAI::Client.new
    @model = @client.models.list[0].id
  end

  def ask(input, **options) = @client.responses.create(model: @model, input:, **options)

  def test_answer
    response = ask("Say hello.")
    refute_empty(response.output_text)
    assert_operator(response.usage.output_tokens, :>, 0)
  end

  def test_stream
    events = @client.responses.stream(model: @model, input: "Count to five.").to_a
    text = events.select { |event| event.type == "response.output_text.delta" }.map(&:delta).join
    refute_empty(text)
    assert_equal(text, events.last.response.output_text)
  end

  def test_thinking
    # Qwen3.5's small models only think when asked to, with an option that isn't in the OpenAI spec.
    response = ask("What is 17 + 25?", extra_body: {chat_template_kwargs: {enable_thinking: true}})
    assert_equal("reasoning", response.output[0].type)
    refute_empty(response.output[0].content[0].text)
    refute_empty(response.output_text)
  end

  def test_function_call
    tools = [{type: "function", name: "get_weather", description: "Gets the weather in a city.", parameters: CITY, strict: true}]
    question = {role: "user", content: "What's the weather in Paris? Use the tool."}
    output = ask([question], tools:).output
    call = output.find { |item| item.type == "function_call" }
    assert_equal("get_weather", call.name)
    assert(JSON.parse(call.arguments)["city"])
    result = {type: "function_call_output", call_id: call.call_id, output: "Sunny, 21 degrees"}
    refute_empty(ask([question, *output, result], tools:).output_text)
  end

  def test_json
    response = ask("What is the capital of France?", text: {format: {type: "json_schema", name: "city", schema: CITY, strict: true}})
    refute_empty(JSON.parse(response.output_text)["city"])
  end

  def test_chat
    question = {model: @model, messages: [{role: "user", content: "Say hello."}]}
    refute_empty(@client.chat.completions.create(**question).choices[0].message.content)
    refute_empty(@client.chat.completions.stream(**question).flat_map(&:choices).map { |choice| choice.delta.content }.join)
  end

  def test_unknown_model
    error = assert_raises(TensorAI::Error) { @client.models.get("no-such-model") }
    assert_equal(404, error.status)
  end
end
