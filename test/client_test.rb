# frozen_string_literal: true

# These tests talk to ../tensorai-test-server, which must be running.
require "json"
require "minitest/autorun"
require "net/http"
require "tensorai"

SERVER = ENV.fetch("TEST_SERVER", "http://127.0.0.1:8787")
ANSWER = "Hello from TensorAI"
MODEL = "qwen3.5-9b"

class City < TensorAI::BaseModel
  required :city, String
  required :population, Integer
end

class ClientTest < Minitest::Test
  def setup
    ENV.update(
      "TENSORAI_API_KEY" => "test-key",
      "TENSORAI_BASE_URL" => "#{SERVER}/v1",
      # Someone who also uses OpenAI has these set. The test server refuses a request that carries any of them.
      "OPENAI_API_KEY" => "key-theirs",
      "OPENAI_ADMIN_KEY" => "admin-theirs",
      "OPENAI_ORG_ID" => "org-theirs",
      "OPENAI_PROJECT_ID" => "project-theirs",
      "OPENAI_WEBHOOK_SECRET" => "secret-theirs",
      "OPENAI_CUSTOM_HEADERS" => "X-Secret: header-theirs\nAuthorization: Bearer header-theirs",
      "OPENAI_BASE_URL" => "http://127.0.0.1:1/theirs"
    )
  end

  def client(**options) = TensorAI::Client.new(**options)

  def ask(input = "Hello", **options) = client.responses.create(model: MODEL, input: input, **options)

  def last = JSON.parse(Net::HTTP.get(URI("#{SERVER}/_last")))

  def test_answer
    assert_equal ANSWER, ask.output_text
  end

  def test_sends_only_our_settings
    ask
    request = last
    assert_equal "/v1/responses", request["path"]
    assert_equal "Bearer test-key", request["headers"]["authorization"]
    assert_equal "tensorai-ruby/#{TensorAI::VERSION}", request["headers"]["user-agent"]
  end

  def test_keeps_your_own_headers
    client(default_headers: {"X-Mine" => "yes"}).responses.create(model: MODEL, input: "Hello")
    assert_equal "yes", last["headers"]["x-mine"]
  end

  def test_stream
    text = client.responses.stream(model: MODEL, input: "Hello").text.to_a.join
    assert_equal ANSWER, text
  end

  def test_thinking
    assert_equal %i[reasoning message], ask(reasoning: {effort: :high}).output.map(&:type)
  end

  def test_function_call
    parameters = {type: :object, properties: {city: {type: :string}}, required: [:city], additionalProperties: false}
    call = ask("Weather?", tools: [{type: :function, name: "get_weather", strict: true, parameters: parameters}]).output.first
    assert_equal "get_weather", call.name
    assert_equal({"city" => "Paris"}, JSON.parse(call.arguments))
  end

  def test_json
    city = ask("Paris", text: City).output.first.content.first.parsed
    assert_equal ["Paris", 2_100_000], [city.city, city.population]
  end

  def test_web_search
    search, message = ask("News?", tools: [{type: :web_search}]).output
    assert_equal :web_search_call, search.type
    assert_equal "https://nasa.gov/news", message.content.first.annotations.first.url
  end

  def test_chat
    question = {model: MODEL, messages: [{role: :user, content: "Hello"}]}
    assert_equal ANSWER, client.chat.completions.create(**question).choices.first.message.content
    chunks = client.chat.completions.stream_raw(**question)
    assert_equal ANSWER, chunks.map { _1.choices.first.delta.content.to_s }.join
  end

  def test_models
    assert_includes client.models.list.data.map(&:id), MODEL
  end

  def test_retries
    assert_equal ANSWER, ask("busy").output_text
  end

  def test_errors
    error = assert_raises(TensorAI::Errors::AuthenticationError) { client(api_key: "wrong").models.list }
    assert_equal "invalid_api_key", error.code
    ENV.delete("TENSORAI_API_KEY")
    assert_match(/TENSORAI_API_KEY/, assert_raises(ArgumentError) { client }.message)
  end
end
