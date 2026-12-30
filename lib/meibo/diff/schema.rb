# frozen_string_literal: true

module Meibo
  module Diff
    class Schema
      DATE_FORMAT = "[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}"
      TIMESTAMP_FORMAT = "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-5][0-9]([.][0-9]+)?(Z|[+-][0-9]{2}(:?[0-9]{2})?)?"

      attr_reader :name, :model, :headers, :columns, :row_separator

      def initialize(name, model, path)
        @name = name
        @model = model
        CSV.open(path, encoding: CSV_ENCODING) do |csv|
          @headers = csv.shift
          @row_separator = csv.row_sep
        end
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
          validate_scalar(value, parsed, info)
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

      private

      # Date.strptime accepts trailing data and Time.iso8601 can roll an
      # impossible date into the next month. Neither is safe for a comparison.
      def validate_scalar(value, parsed, info)
        valid = case parsed
                when Date then value.match?(/\A#{DATE_FORMAT}\z/o)
                when Time
                  text = value.strip
                  text.match?(/\A#{TIMESTAMP_FORMAT}\z/io) && Date.valid_date?(*text[0, 10].split("-").map(&:to_i))
                when Integer then parsed.between?(-(2**127), (2**127) - 1)
                else return
                end
        raise InvalidDataTypeError.new(field: value, field_info: info) unless valid
      end
    end
  end
end
