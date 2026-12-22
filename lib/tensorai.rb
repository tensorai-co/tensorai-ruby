# frozen_string_literal: true

require "openai"
require_relative "tensorai/version"

# The Ruby library for the TensorAI API.
module TensorAI
  BASE_URL = "https://api.tensorai.co/v1"

  # The errors a request can raise, such as TensorAI::Errors::RateLimitError.
  Errors = OpenAI::Errors
  # The parent of a class that describes the JSON you want back.
  BaseModel = OpenAI::BaseModel

  # Calls the TensorAI API.
  class Client < OpenAI::Client
    # The key defaults to TENSORAI_API_KEY, and the address to TENSORAI_BASE_URL or ours.
    # Other options, such as `timeout` and `max_retries`, are the parent class's.
    def initialize(api_key: ENV["TENSORAI_API_KEY"], base_url: nil, default_headers: nil, **options)
      if api_key.to_s.empty?
        raise ArgumentError, "No API key. Set TENSORAI_API_KEY, or pass api_key to the client."
      end

      super(
        **options,
        api_key: api_key,
        base_url: base_url || ENV["TENSORAI_BASE_URL"] || BASE_URL,
        # `nil`, and headers marked as resolved, stop the parent class from reading OPENAI_ settings and
        # sending them to TensorAI.
        admin_api_key: nil,
        organization: nil,
        project: nil,
        webhook_secret: nil,
        default_headers: OpenAI::Internal::ClientOptions::ResolvedHeaders.new.replace(default_headers.to_h)
      )
    end

    private def user_agent = "tensorai-ruby/#{VERSION}"
  end
end
