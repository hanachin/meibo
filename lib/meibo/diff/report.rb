# frozen_string_literal: true

module Meibo
  module Diff
    class Report
      Summary = Data.define(:before_count, :after_count, :matched_count, :updated_count, :hold_reason) do
        def before_match_rate = matched_count&.fdiv(before_count)
        def after_match_rate = matched_count&.fdiv(after_count)
        def added_count = (after_count - matched_count unless hold_reason)
        def removed_candidate_count = (before_count - matched_count unless hold_reason)
      end

      attr_reader :summary

      def initialize(store, scope, before, after)
        @store = store
        @summary = (before.schemas.keys | after.schemas.keys).sort.to_h do |table|
          matched = store.match_count(table) if before.schemas.key?(table) && after.schemas.key?(table)
          reason = scope.hold_reason(table, before, after, matched)
          updated = store.compare(before.schemas.fetch(table)) unless reason
          [table, Summary.new(before.counts[table], after.counts[table], matched, updated, reason)]
        end.freeze
      end

      def on_hold?
        summary.each_value.any?(&:hold_reason)
      end

      def each_change(table: nil, &)
        return enum_for(__method__, table: table) unless block_given?

        check_open!
        raise ArgumentError, "Unknown roster table" unless table.nil? || Roster::TABLES.value?(table)

        summary.each do |name, stats|
          next if stats.hold_reason || (table && table != name)

          @store.each_change(name, &)
        end
        nil
      end

      def close
        @store = nil
      end

      private

      def check_open!
        raise Meibo::Error, "Comparison is closed" unless @store
      end
    end
  end
end
