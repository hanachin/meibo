# frozen_string_literal: true

module Meibo
  module Diff
    # Only explicitly requested scalar attributes can leave the backend.
    class Projection
      attr_reader :target, :key, :kind, :fields

      def initialize(profile, table, name, fields, many:)
        model = profile.data_model_for(Roster::TABLES.key(table))
        @target, @key, @kind = References.resolve(table, name, model)
        raise ArgumentError, "Use each_related_batch for collections and preload for single records" if many == (kind == :one)

        @model = profile.data_model_for(Roster::TABLES.key(target))
        allowed = @model.attribute_names - %i[password date_last_modified] - Array(@model.converters[:list])
        raise ArgumentError, "Expected unique scalar projection fields, excluding passwords and date_last_modified" unless fields.is_a?(Array) && !fields.empty? && (fields - allowed).empty? && fields.uniq == fields

        @fields = fields.dup.freeze
      end

      def project(row)
        return unless row

        fields.to_h { |field| [field, row.fetch(field).freeze] }.freeze
      end

      # Decode the normalized scalar values emitted by a CSV-backed store.
      def decode(values)
        fields.each_with_index.to_h { |field, index| [field, cast(field, values.fetch(index)).freeze] }.freeze
      end

      private

      def cast(field, value)
        return if value.nil?

        converters = @model.converters
        return value == "true" if converters[:boolean]&.include?(field)
        return Integer(value, 10) if converters[:integer]&.include?(field) || converters[:year]&.include?(field)
        return Date.iso8601(value) if converters[:date]&.include?(field)

        value
      end
    end
  end
end
