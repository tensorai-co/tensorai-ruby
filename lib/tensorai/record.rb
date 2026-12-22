# frozen_string_literal: true

module TensorAI
  # A part of an answer. Its fields are methods, and it goes back to the server exactly as it came:
  #
  #   response.usage.output_tokens
  #   response.to_h # the JSON it came from
  #
  # A field that the specification allows to be missing is nil.
  class Record
    NAMES = Spec::FIELDS.values.flatten.to_h { |field| [field.name.to_sym, true] }.freeze
    private_constant :NAMES

    def self.wrap(value)
      case value
      when Hash then new(value)
      when Array then value.map { |item| wrap(item) }
      else value
      end
    end

    def initialize(data)
      @data = data
      @fields = {}
    end

    def [](name) = @fields[name.to_s] ||= Record.wrap(@data[name.to_s])

    # The answer as plain text, without thinking or calls.
    def output_text
      messages = (self[:output] || []).select { |item| item.type == "message" }
      messages.flat_map(&:content).select { |part| part.type == "output_text" }.map(&:text).join
    end

    def to_h = @data
    def to_json(*) = @data.to_json(*)
    def inspect = "#<#{self.class} #{@data}>"
    def ==(other) = other.is_a?(Record) && to_h == other.to_h

    private

    def respond_to_missing?(name, _all = false) = @data.key?(name.to_s) || NAMES.key?(name)
    def method_missing(name, *arguments) = arguments.empty? && respond_to_missing?(name) ? self[name] : super
  end
end
