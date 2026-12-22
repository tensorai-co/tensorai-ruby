# frozen_string_literal: true

module TensorAI
  # What every failed request raises.
  class Error < StandardError
    # Such as "rate_limit_exceeded".
    attr_reader :code
    # The HTTP status, or nil if the server didn't answer with an error.
    attr_reader :status
    # The option at fault, if there is one.
    attr_reader :param

    def initialize(message, code: nil, status: nil, param: nil)
      super(status ? "#{message} (status #{status})" : message)
      @code = code
      @status = status
      @param = param
    end

    # Reads the error that a server sent.
    def self.from(error, status = nil)
      error = {"message" => error.to_s} unless error.is_a?(Hash)
      message = error["message"].to_s
      new(message.empty? ? "The request failed." : message, code: error["code"]&.to_s, status:, param: error["param"]&.to_s)
    end
  end
end
