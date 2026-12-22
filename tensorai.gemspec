# frozen_string_literal: true

require_relative "lib/tensorai/version"

Gem::Specification.new do |spec|
  spec.name = "tensorai"
  spec.version = TensorAI::VERSION
  spec.summary = "The Ruby library for the TensorAI API"
  spec.authors = ["TensorAI"]
  spec.homepage = "https://tensorai.co"
  spec.license = "Apache-2.0"
  spec.metadata = {"source_code_uri" => "https://github.com/tensorai-co/tensorai-ruby", "rubygems_mfa_required" => "true"}
  spec.required_ruby_version = ">= 3.3.0"
  spec.files = Dir["lib/**/*.rb"] + ["README.md", "LICENSE"]
  spec.add_dependency "openai", "~> 1.18"
end
