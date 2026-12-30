# frozen_string_literal: true

require_relative "../../lib/meibo/version"

Gem::Specification.new do |spec|
  spec.name = "meibo-duckdb"
  spec.version = Meibo::VERSION
  spec.authors = ["Seiei Miyagi"]
  spec.summary = "DuckDB backend for Meibo Bulk ZIP comparisons"
  spec.homepage = "https://github.com/hanachin/meibo"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*.rb"] + ["README.md"] }

  spec.add_dependency "duckdb", "~> 2.0.1.0"
  spec.add_dependency "meibo", Meibo::VERSION
end
