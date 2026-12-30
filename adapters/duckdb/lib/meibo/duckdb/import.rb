# frozen_string_literal: true

module Meibo
  module Diff
    class DuckDBBackend
      # All identifiers are generated from positions or trusted profile
      # attributes. No ZIP names, CSV headers or field values become SQL.
      class Import
        FULLY_QUOTED = /\A"[^"\r\n]*"(?:,"[^"\r\n]*")*\z/

        def self.column_name(column, index)
          column.is_a?(Symbol) ? "m_#{column}" : "extension_#{index}"
        end

        def initialize(schema)
          @schema = schema
          @rules = schema.model.converters
        end

        # Even in strict mode, DuckDB skips blank rows and accepts an extra
        # trailing delimiter. Check simple rows without allocating fields.
        # Count delimiters for plain rows, pairs of quotes for simple fully
        # quoted rows. Leave mixed quoting, escaped quotes and newlines to CSV.
        def check_structure(path)
          width = @schema.columns.size
          File.foreach(path, @schema.row_separator, encoding: CSV_ENCODING, chomp: true) do |line|
            if line.include?('"')
              next if line.count('"') == width * 2 && FULLY_QUOTED.match?(line)

              return check_quoted_rows(path, width)
            end
            raise InvalidInput, "Wrong number of columns in #{@schema.name}" unless line.count(",") + 1 == width
          end
        end

        def create_table(table)
          raw = @schema.columns.each_index.map { |index| "'c#{index}': 'VARCHAR'" }
          selected = @schema.columns.each_with_index.map do |column, index|
            "#{convert(column, "c#{index}")} AS #{self.class.column_name(column, index)}"
          end
          <<~SQL
            CREATE TABLE #{table} AS
            SELECT #{selected.join(", ")}
            FROM read_csv(?, auto_detect=false, header=true, columns={#{raw.join(", ")}},
                          delim=',', quote='"', escape='"', nullstr=['', 'NULL'], strict_mode=true)
          SQL
        end

        private

        def check_quoted_rows(path, width)
          CSV.foreach(path, encoding: CSV_ENCODING) do |row|
            raise InvalidInput, "Wrong number of columns in #{@schema.name}" unless row.size == width
          end
        end

        def applies?(rule, column)
          @rules[rule]&.include?(column)
        end

        def convert(column, raw)
          value = normalized(column, raw)
          invalid = invalid_conditions(column, raw, value)
          return value if invalid.empty?

          "CASE WHEN #{invalid.join(" OR ")} THEN error('invalid field') ELSE #{value} END"
        end

        def normalized(column, raw)
          return list(raw) if applies?(:list, column)
          return "try_cast(#{raw} AS BOOLEAN)" if applies?(:boolean, column)
          return "try_strptime(#{raw}, '%Y-%m-%d')::DATE" if applies?(:date, column)
          return timestamp(raw) if applies?(:datetime, column)
          return "try_cast(#{raw} AS HUGEINT)" if applies?(:integer, column) || applies?(:year, column)

          raw
        end

        # Match String#split(",").map(&:strip), including trailing empty items.
        def list(raw)
          <<~SQL.strip
            CASE WHEN #{raw} IS NULL OR rtrim(#{raw}, ',') = '' THEN []::VARCHAR[]
            ELSE list_transform(string_split(rtrim(#{raw}, ','), ','),
                                lambda item: trim(item, concat(' ',chr(9),chr(10),chr(11),chr(12),chr(13)))) END
          SQL
        end

        # Compare instants including fractional precision beyond microseconds.
        def timestamp(raw)
          seconds = "try_cast(regexp_replace(upper(trim(#{raw})), '[.][0-9]+', '') AS TIMESTAMPTZ)"
          fraction = "rtrim(regexp_extract(#{raw}, '[.]([0-9]+)', 1), '0')"
          "epoch_us(#{seconds})::VARCHAR || '.' || #{fraction}"
        end

        def invalid_conditions(column, raw, value)
          conditions = []
          conditions << "#{raw} IS NULL" if applies?(:required, column)
          conditions << "#{raw} NOT IN ('true', 'false')" if applies?(:boolean, column)
          conditions << "#{raw} NOT IN ('active', 'tobedeleted')" if applies?(:status, column)
          conditions << enum_invalid(column, raw) if applies?(:enum, column)
          conditions << "NOT regexp_full_match(#{raw}, '[0-9]+年度')" if applies?(:format, column)
          conditions << "regexp_matches(#{raw}, '[ｦ-ｯｱ-ﾝ]')" if applies?(:fullwidth, column)
          conditions.concat(type_errors(column, raw, value))
        end

        def type_errors(column, raw, value)
          return list_errors(column, value) if applies?(:list, column)

          errors = []
          errors << "(#{raw} IS NOT NULL AND (#{value}) IS NULL)" if value != raw
          errors << "NOT regexp_full_match(#{raw}, '[[:space:]]*[+-]?[0-9](_?[0-9])*[[:space:]]*')" if applies?(:integer, column) || applies?(:year, column)
          errors << "NOT regexp_full_match(#{raw}, '#{Schema::DATE_FORMAT}')" if applies?(:date, column)
          errors << "NOT regexp_full_match(upper(trim(#{raw})), '#{Schema::TIMESTAMP_FORMAT}')" if applies?(:datetime, column)
          errors
        end

        def list_errors(column, value)
          errors = []
          errors << "len(#{value}) = 0" if applies?(:required, column)
          errors << invalid_item(value, "[{][^:}]+:[^}]+[}]") if applies?(:user_ids, column)
          errors << invalid_item(value, "P[1-6]|[JHE][1-3]") if applies?(:mext_grade_code, column)
          errors
        end

        def invalid_item(value, pattern)
          "len(list_filter(#{value}, lambda item: NOT regexp_full_match(item, '#{pattern}'))) > 0"
        end

        def enum_invalid(column, raw)
          choices = @rules[:enum].fetch(column)
          literals = choices.grep(String).map { |choice| "'#{choice.gsub("'", "''")}'" }
          condition = "#{raw} NOT IN (#{literals.join(", ")})"
          condition += " AND NOT regexp_full_match(#{raw}, 'ext:[a-zA-Z0-9._-]+')" if choices.include?(ENUM_EXT_PATTERN)
          "(#{condition})"
        end
      end
    end
  end
end
