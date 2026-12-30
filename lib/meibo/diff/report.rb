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

      def initialize(store, scope, before, after, profile)
        @profile = profile
        @store = store
        @summary = (before.schemas.keys | after.schemas.keys).sort.to_h do |table|
          matched = store.match_count(table) if before.schemas.key?(table) && after.schemas.key?(table)
          reason = scope.hold_reason(table, before, after, matched)
          updated = store.compare(before.schemas.fetch(table)) unless reason
          [table, Summary.new(before.counts[table], after.counts[table], matched, updated, reason)]
        end.freeze
      end

      # The store may contain entire user records including credentials.
      def inspect = "#<#{self.class} tables=#{summary.keys.inspect}>"

      def on_hold?
        summary.each_value.any?(&:hold_reason)
      end

      def each_change(table: nil)
        return enum_for(__method__, table: table) unless block_given?

        check_open!
        raise ArgumentError, "Unknown roster table" unless table.nil? || Roster::TABLES.value?(table)

        summary.each do |name, stats|
          next if stats.hold_reason || (table && table != name)

          @store.each_change(name) do |change|
            yield change
            # An external Enumerator can be suspended at yield until after close.
            check_open!
          end
        end
        nil
      end

      def each_change_batch(table:, size: 1000, preload: {})
        return enum_for(__method__, table: table, size: size, preload: preload) unless block_given?

        check_batch!(table, size)
        raise ArgumentError, "Expected a hash of related records to fields" unless preload.is_a?(Hash)

        projections = preload.to_h { |name, fields| [name, Projection.new(@profile, table, name, fields, many: false)] }
        return unless comparable?(table)

        @store.to_enum(:each_preloaded, table, projections).each_slice(size) do |rows|
          yield Batch.new(rows)
          check_open!
        end
        nil
      end

      def each_related_batch(from:, relation:, side:, size: 1000, fields: [:sourced_id])
        return enum_for(__method__, from: from, relation: relation, side: side, size: size, fields: fields) unless block_given?

        check_batch!(from, size)
        raise ArgumentError, "Expected :before or :after" unless %i[before after].include?(side)

        projection = Projection.new(@profile, from, relation, fields, many: true)
        return unless comparable?(from)

        @store.to_enum(:each_related, from, side, projection).each_slice(size) do |rows|
          yield rows
          check_open!
        end
        nil
      end

      def close
        @store = nil
      end

      private

      def check_batch!(table, size)
        check_open!
        raise ArgumentError, "Unknown roster table" unless Roster::TABLES.value?(table)
        raise ArgumentError, "Expected a positive batch size" unless size.is_a?(Integer) && size.positive?
      end

      def comparable?(table)
        summary.key?(table) && summary.fetch(table).hold_reason.nil?
      end

      def check_open!
        raise Meibo::Error, "Comparison is closed" unless @store
      end
    end
  end
end
