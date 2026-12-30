# frozen_string_literal: true

module Meibo
  module Diff
    # Source, coverage and completeness are assertions by the caller. A CSV
    # manifest alone cannot establish that a missing ID is a deletion.
    class Scope
      Generation = Data.define(:source, :coverage, :complete)

      def initialize(before:, after:, stable_ids:, minimum_overlap: {})
        @before = generation(**before)
        @after = generation(**after)
        @stable_ids = tables(stable_ids)
        tables(minimum_overlap.keys)
        minimum_overlap.each_value do |ratio|
          raise ArgumentError, "Expected minimum overlap between 0 and 1" unless ratio.is_a?(Numeric) && ratio.between?(0, 1)
        end
        @minimum_overlap = minimum_overlap
      end

      def hold_reason(table, before, after, matched)
        return :absent unless before.schemas.key?(table) && after.schemas.key?(table)
        return :schema_changed unless before.schemas[table].headers == after.schemas[table].headers
        return :source_changed if @before.source != @after.source || before.source != after.source
        return :coverage_changed if @before.coverage != @after.coverage
        return :incomplete unless complete?(table)
        return :unconfirmed_ids unless @stable_ids.include?(table)

        check_overlap(table, matched, before.counts.fetch(table), after.counts.fetch(table))
      end

      private

      def complete?(table)
        @before.complete.include?(table) && @after.complete.include?(table)
      end

      # Check both directions: one side could be a small subset of the other.
      def check_overlap(table, matched, before, after)
        return :low_overlap if matched.zero? && !@minimum_overlap.key?(table)

        :low_overlap if matched.fdiv([before, after].max) < @minimum_overlap.fetch(table, 0)
      end

      def generation(source:, coverage:, complete:)
        raise ArgumentError, "Expected nonempty source and coverage strings" unless [source, coverage].all? { |value| value.is_a?(String) && !value.strip.empty? }

        Generation.new(source, coverage, tables(complete))
      end

      def tables(names)
        raise ArgumentError, "Expected an array of roster tables" unless names.is_a?(Array) && (names - Roster::TABLES.values).empty?

        names
      end
    end
  end
end
