# frozen_string_literal: true

require "tmpdir"

module Meibo
  module Diff
    class InvalidInput < Meibo::Error; end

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
          report = Report.new(store, policy, before, after)
          yield report
        ensure
          report&.close
          store&.close
        end
      end

      private

      def backend_class(name)
        return RubyBackend if name == :ruby

        raise ArgumentError, "Unknown comparison backend"
      end
    end
  end
end
