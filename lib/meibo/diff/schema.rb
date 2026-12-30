# frozen_string_literal: true

module Meibo
  module Diff
    class Schema
      attr_reader :name, :model, :headers, :columns

      def initialize(name, model, path)
        @name = name
        @model = model
        @headers = CSV.open(path, encoding: CSV_ENCODING, &:shift)
        raise InvalidInput, "Missing or duplicate headers in #{name}" unless headers&.none? { |field| field.nil? || field.empty? } && headers.uniq == headers

        model.validate_header_fields(headers)
        headers.each(&:freeze)
        @columns = model.attribute_names + headers.drop(model.header_fields.size)
      end

      # Use the declared positions even where inherited header converters
      # translate an extension to a different key than its CSV header.
      def parse(fields, line)
        raise InvalidInput, "Wrong number of columns in #{name} at row #{line}" unless fields.size == columns.size

        columns.each_with_index.to_h do |column, index|
          value = fields[index]
          info = CSV::FieldInfo.new(index, line, column, false)
          parsed = model.parser_converters.call(value, info)
          # The legacy status converter validates but discards valid statuses.
          parsed = value if column == :status && ![nil, "", "NULL"].include?(value)
          [column, parsed]
        end
      rescue InvalidDataTypeError => e
        raise InvalidInput, "Invalid #{name}.#{e.field_info.header} at row #{line}", cause: nil
      end

      def changed_fields(before, after)
        columns.each_index.filter_map { |index| headers[index] if before[columns[index]] != after[columns[index]] }
      end
    end
  end
end
