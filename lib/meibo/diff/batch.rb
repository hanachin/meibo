# frozen_string_literal: true

module Meibo
  module Diff
    class Batch
      include Enumerable

      def initialize(rows)
        @records = {}.compare_by_identity
        rows.each do |change, before, after|
          @records[change] = { before: before, after: after }
        end
      end

      def each(&)
        return enum_for(__method__) unless block_given?

        @records.each_key(&)
        self
      end

      def size = @records.size
      def inspect = "#<#{self.class} size=#{size}>"

      def related(change, name, side:)
        records = @records.fetch(change) { raise ArgumentError, "Change does not belong to this batch" }
        loaded = records.fetch(side) { raise ArgumentError, "Expected :before or :after" }
        loaded.fetch(name) { raise NotPreloadedError, "Relation was not preloaded" }
      end
    end
  end
end
