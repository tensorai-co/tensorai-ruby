# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"

module TensorAI
  # Calls the API.
  class Client
    BASE_URL = "https://api.tensorai.co/v1"
    BROKEN = [SystemCallError, IOError, SocketError, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse, Timeout::Error].freeze
    private_constant :BROKEN

    attr_reader :base_url, :responses, :chat, :models

    # Without api_key and base_url, TENSORAI_API_KEY and TENSORAI_BASE_URL are used.
    #
    # base_url can be any server that follows the OpenAI API specification, such as
    # http://localhost:8000/v1. Without a path, /v1 is added. The timeout, in seconds, is the longest
    # the server may stay silent.
    def initialize(api_key: nil, base_url: nil, timeout: 600, max_retries: 2, headers: {})
      key = (api_key || ENV["TENSORAI_API_KEY"]).to_s.strip
      @base_url = [base_url, ENV["TENSORAI_BASE_URL"], BASE_URL].map { |url| url.to_s.strip }.find { |url| !url.empty? }.sub(%r{/+\z}, "")
      raise Error.new("No API key. Set TENSORAI_API_KEY, or pass api_key.", code: "no_api_key") if key.empty? && @base_url == BASE_URL

      @base_url += "/v1" if path_of(@base_url).empty?
      @timeout = timeout
      @max_retries = max_retries
      @headers = {"User-Agent" => "tensorai-ruby/#{VERSION}", "Accept-Encoding" => "identity", "Content-Type" => "application/json", **headers}
      @headers["Authorization"] = "Bearer #{key}" unless key.empty?
      raise Error.new("API keys and headers can't have line breaks.", code: "invalid_header") if @headers.values.any?(/[\r\n]/)

      @responses = Responses.new(self)
      @chat = Chat.new(Completions.new(self))
      @models = Models.new(self)
    end

    # Leaves the key out.
    def inspect = "#<#{self.class} #{base_url}>"

    # @private Returns the whole answer once it has the right shape.
    def get(method, path, shape, params = nil)
      body = open(method, path, params, &:read_body)
      decode(body.force_encoding("UTF-8"), shape)
    end

    # @private Yields each event of the answer, up to its last.
    def stream(path, shape, params)
      open("POST", path, params.merge(stream: true)) do |response|
        rest = "".b
        response.read_body do |part|
          rest << part
          while (lines = rest.slice!(/\A.*?\r?\n\r?\n/m))
            data = lines.force_encoding("UTF-8").lines(chomp: true).filter_map { |line| line[/\Adata: ?(.*)/m, 1] }.join("\n")
            next if data.empty?
            return if data == "[DONE]"

            event = decode_event(data, shape)
            begin
              yield event
            rescue *BROKEN
              raise FromBlock
            end
            return if finished?(event)
          end
        end
        raise Error.new("The stream ended before the answer was complete.", code: "stream_ended")
      end
    rescue FromBlock => error
      raise error.cause
    end

    # Carries the block's own errors past the ones of the connection.
    class FromBlock < StandardError; end
    private_constant :FromBlock

    private

    def path_of(url)
      uri = URI(url)
      return uri.path if uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
      raise URI::InvalidURIError
    rescue URI::InvalidURIError
      raise Error.new("The base URL must look like http://localhost:8000/v1, not #{url.inspect}.", code: "invalid_base_url")
    end

    # Sends a request, and again if that may help. Gives the answer to the block while the connection is open.
    def open(method, path, params)
      uri = URI(@base_url + path)
      body = JSON.generate(params.except(:extra_body).merge(params[:extra_body] || {})) if params
      options = {use_ssl: uri.scheme == "https", open_timeout: @timeout, read_timeout: @timeout, write_timeout: @timeout, max_retries: 0}
      (0..).each do |attempt|
        answered = false
        wait = nil
        begin
          Net::HTTP.start(uri.hostname, uri.port, options) do |http|
            request = Net::HTTPGenericRequest.new(method, !body.nil?, true, uri, @headers)
            request.body = body
            http.request(request) do |response|
              answered = response.is_a?(Net::HTTPSuccess)
              return yield(response) if answered
              wait = Float(response["Retry-After"], exception: false)
              raise from_status(response.code.to_i, response.read_body)
            end
          end
        rescue Error, *BROKEN => error
          error = from_connection(error) unless error.is_a?(Error)
          wait ||= [0.5 * 2**attempt, 8].min * rand(0.75..1.25)
          temporary = error.code == "connection_failed" || [408, 429].include?(error.status) || error.status.to_i >= 500
          raise error if answered || !temporary || attempt >= @max_retries || wait > 60
          sleep([wait, 0].max)
        end
      end
    end

    def decode(text, shape)
      data = JSON.parse(text)
      problem = Spec.check(data, shape)
      raise Error.new("The answer doesn't follow the OpenAI API specification: #{problem}.", code: "invalid_response") if problem
      Record.new(data)
    rescue JSON::ParserError, EncodingError
      raise Error.new("The answer doesn't follow the OpenAI API specification: it isn't JSON.", code: "invalid_response")
    end

    def decode_event(text, shape)
      error = text.include?('"error"') && JSON.parse(text)
      error = nil unless error.is_a?(Hash)
      raise Error.from(error["error"] || error) if error && (error["error"] || error["type"] == "error")
      decode(text, shape)
    rescue JSON::ParserError
      decode(text, shape)
    end

    # Whether an event ends the answer. Raises an error if the answer failed.
    def finished?(event)
      check_failure(event[:response]) if event[:type] == "response.failed"
      ["response.completed", "response.incomplete", "response.failed"].include?(event[:type])
    end

    def check_failure(response)
      raise Error.from(response.error&.to_h || {"message" => "The answer failed.", "code" => "server_error"}) if response.error || response.status == "failed"
      response
    end
    public :check_failure

    def from_status(status, body)
      error = JSON.parse(body)
      error = error["error"] if error.is_a?(Hash)
      Error.from(error || body[0, 300], status)
    rescue JSON::ParserError, EncodingError
      Error.from(body[0, 300].force_encoding("UTF-8").scrub.strip, status)
    end

    def from_connection(error)
      return Error.new("The server took too long.", code: "timeout") if error.is_a?(Timeout::Error)
      Error.new("The connection failed: #{error.message}", code: "connection_failed")
    end
  end

  # The Responses API: answers, with thinking, tools and web search.
  class Responses
    def initialize(client)
      @client = client
    end

    # Returns the whole answer at once. Options that aren't in the OpenAI spec go in extra_body.
    def create(model:, input:, **options)
      @client.check_failure(@client.get("POST", "/responses", "response", {model:, input:, **options}))
    end

    # Yields the answer's events as they come. Without a block, returns them as an Enumerator.
    def stream(model:, input:, **options, &block)
      return enum_for(:stream, model:, input:, **options) unless block
      @client.stream("/responses", "event", {model:, input:, **options}, &block)
    end
  end

  Chat = Struct.new(:completions)

  # The Chat Completions API.
  class Completions
    def initialize(client)
      @client = client
    end

    # Returns the whole answer at once. Options that aren't in the OpenAI spec go in extra_body.
    def create(model:, messages:, **options)
      @client.get("POST", "/chat/completions", "completion", {model:, messages:, **options})
    end

    # Yields the answer's parts as they come. Without a block, returns them as an Enumerator.
    def stream(model:, messages:, **options, &block)
      return enum_for(:stream, model:, messages:, **options) unless block
      @client.stream("/chat/completions", "chunk", {model:, messages:, **options}, &block)
    end
  end

  # What the server can run.
  class Models
    def initialize(client)
      @client = client
    end

    def list = @client.get("GET", "/models", "models").data
    def get(id) = @client.get("GET", "/models/#{URI.encode_uri_component(id)}", "model")
  end
end
