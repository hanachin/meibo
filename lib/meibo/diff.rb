# frozen_string_literal: true

require "tmpdir"

module Meibo
  module Diff
    class InvalidInput < Meibo::Error; end

    class NotPreloadedError < Meibo::Error; end

    Related = Data.define(:parent_id, :record)
    Change = Data.define(:table, :id, :kind, :fields)

    class << self
      def compare(previous_zip, current_zip, profile:, scope:, backend: :ruby, **)
        raise ArgumentError, "compare requires a block" unless block_given?

        Source.validate_profile!(profile)
        policy = Scope.new(**scope)
        store_class = backend_class(backend)
        Dir.mktmpdir("meibo-diff-") do |directory|
          store = store_class.new(directory, **)
          source = Source.new(profile, store, directory)
          before = source.read(previous_zip, :before)
          after = source.read(current_zip, :after)
          report = Report.new(store, policy, before, after, profile)
          yield report
        ensure
          report&.close
          store&.close
        end
      end

      private

      def backend_class(name)
        return RubyBackend if name == :ruby

        if name == :duckdb
          return DuckDBBackend if defined?(DuckDBBackend)

          raise NotSupportedError, "Install meibo-duckdb and require meibo/duckdb to use the DuckDB backend"
        end

        raise ArgumentError, "Unknown comparison backend"
      end
    end
  end
end
