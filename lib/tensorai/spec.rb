# frozen_string_literal: true

module TensorAI
  # What an answer must contain, from the OpenAI API specification, and the check for it.
  module Spec
    # Each line is a shape and its fields:
    #
    #   name:kind     must be there
    #   name:kind?    must be there, but may be null
    #   name?:kind    may be missing or null
    #
    # A kind is string, number, any, or another shape. [kind] is a list. @ means the shape is named by
    # the value's own type, and types that aren't listed here are let through.
    #
    # A few details that vLLM and llama.cpp leave out may be missing here, though the specification
    # requires them. The answer is complete without them.
    SHAPES = <<~TEXT
      response id:string object:string created_at:number status?:string model:string output:[@] usage?:usage error?:failure incomplete_details?:any
      message id:string role:string status:string content:[@]
      output_text text:string annotations:[@] logprobs:[any]?
      refusal refusal:string
      reasoning id:string summary:[any] content?:[@]
      function_call call_id:string name:string arguments:string
      web_search_call id:string status:string action?:any
      url_citation url:string title:string start_index:number end_index:number
      usage input_tokens:number input_tokens_details:any output_tokens:number output_tokens_details?:any total_tokens:number
      failure code:string message:string
      event sequence_number?:number
      start id:string object:string
      response.created response:start
      response.in_progress response:start
      response.completed response:response
      response.incomplete response:response
      response.failed response:response
      response.output_item.added output_index:number item:@
      response.output_item.done output_index:number item:@
      response.output_text.delta item_id:string output_index:number content_index:number delta:string
      response.output_text.done item_id:string output_index:number content_index:number text:string
      response.reasoning_text.delta item_id:string output_index:number content_index:number delta:string
      response.function_call_arguments.delta item_id:string output_index:number delta:string
      response.function_call_arguments.done item_id:string output_index:number arguments:string
      error message:string code:string? param:string?
      completion id:string object:string created:number model:string choices:[choice] usage?:chat_usage
      choice index:number finish_reason:string message:chat_message
      chat_message role:string content:string? refusal?:string tool_calls?:[tool_call]
      tool_call id:string type:string function:function
      function name:string arguments:string
      chat_usage prompt_tokens:number completion_tokens:number total_tokens:number
      chunk id:string object:string created:number model:string choices:[chunk_choice] usage?:chat_usage
      chunk_choice index:number delta:delta finish_reason?:string
      delta content?:string refusal?:string tool_calls?:[call_part]
      call_part index:number id?:string function?:any
      models object:string data:[model]
      model id:string object:string created:number owned_by:string
    TEXT

    Field = Struct.new(:name, :optional, :kind, :nullable)

    FIELDS = SHAPES.lines.to_h do |line|
      shape, *fields = line.split
      [shape, fields.map { |field| Field.new(*field.match(/\A(\w+)(\?)?:(.+?)(\?)?\z/).captures) }]
    end.freeze

    # Says what's wrong with a value, or nil if it has the right shape.
    def self.check(value, kind, path = "")
      here = path.empty? ? "the answer" : path
      case kind
      when "any" then return
      when "string" then return value.is_a?(String) ? nil : "#{here} should be text"
      when "number" then return value.is_a?(Numeric) ? nil : "#{here} should be a number"
      when /\A\[(.+)\]\z/
        inner = $1
        return "#{here} should be a list" unless value.is_a?(Array)
        value.each_with_index { |item, i| check(item, inner, "#{path}[#{i}]")&.then { |problem| return problem } }
        return
      end
      return "#{here} should be an object" unless value.is_a?(Hash)

      prefix = path.empty? ? "" : "#{path}."
      fields = FIELDS.fetch(kind, [])
      if ["@", "event"].include?(kind)
        return "#{prefix}type should be text" unless value["type"].is_a?(String)
        fields += FIELDS.fetch(value["type"], [])
      end
      fields.each do |field|
        return "#{prefix}#{field.name} is missing" unless value.key?(field.name) || field.optional
        next if value[field.name].nil? && (field.optional || field.nullable)
        problem = check(value[field.name], field.kind, prefix + field.name)
        return problem if problem
      end
      nil
    end
  end
end
