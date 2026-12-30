# frozen_string_literal: true

module Meibo
  module Diff
    class DuckDBBackend
      def initialize(directory, memory_limit_mib: 256, threads: 2)
        @directory = directory
        @schemas = {}
        @available = {}
        @output_id = 0
        @readers = []
        config = configuration(memory_limit_mib, threads)
        @database = ::DuckDB::Database.open(File.join(directory, "snapshots.db"), config: config)
        @connection = @database.connect
      rescue ::DuckDB::Error
        close
        raise
      end

      def close
        @readers.each(&:close)
        @readers.clear
      ensure
        @connection&.disconnect
        @database&.close
      end

      def load_table(side, schema, path)
        table = "#{side}_#{schema.name}"
        importer = Import.new(schema)
        importer.check_structure(path)
        @connection.query(importer.create_table(table), path)
        count, distinct = @connection.query("SELECT count(*), count(DISTINCT m_sourced_id) FROM #{table}").first
        raise InvalidInput, "Missing or duplicate sourcedId in #{schema.name}" unless count == distinct

        count
      rescue ::DuckDB::Error => e
        # CSV errors may contain complete input rows. Keep them out of logs.
        raise unless %i[invalid_input conversion csv].include?(e.error_type)

        raise InvalidInput, "Invalid CSV data in #{side} #{schema.name}", cause: nil
      end

      def validate(side, schemas, profile)
        @available[side] = schemas.keys
        Validation.new(@connection, side, schemas).check(profile)
      end

      def match_count(table)
        @connection.query("SELECT count(*) FROM before_#{table} JOIN after_#{table} USING (m_sourced_id)").first.first
      end

      def compare(schema)
        table = schema.name
        @schemas[table] = schema
        fields = schema.columns.each_with_index.drop(1).map do |column, index|
          name = Import.column_name(column, index)
          "CASE WHEN a.#{name} IS DISTINCT FROM b.#{name} THEN '#{index}' END"
        end
        @connection.query(<<~SQL)
          CREATE TABLE changes_#{table} AS
          SELECT coalesce(a.m_sourced_id, b.m_sourced_id) AS id,
            CASE WHEN a.m_sourced_id IS NULL THEN 'added'
                 WHEN b.m_sourced_id IS NULL THEN 'removed_candidate'
                 ELSE 'updated' END AS kind,
            CASE WHEN a.m_sourced_id IS NOT NULL AND b.m_sourced_id IS NOT NULL
                 THEN concat_ws(',', #{fields.join(", ")}) END AS fields
          FROM before_#{table} a FULL OUTER JOIN after_#{table} b USING (m_sourced_id)
          WHERE kind <> 'updated' OR fields <> ''
        SQL
        @connection.query("SELECT count(*) FROM changes_#{table} WHERE kind = 'updated'").first.first
      end

      def each_change(table)
        copy_rows("SELECT id, kind, fields FROM changes_#{table} ORDER BY id") do |row|
          yield change_for(table, *row)
        end
      end

      def each_preloaded(table, projections)
        query = BatchQuery.new(table, @available)
        copy_rows(query.preload(projections)) do |values|
          change = change_for(table, *values.shift(3))
          before = decode_projections(projections, values)
          after = decode_projections(projections, values)
          yield change, before, after
        end
      end

      def each_related(table, side, projection)
        return unless @available.fetch(side).include?(projection.target)

        query = BatchQuery.new(table, @available)
        copy_rows(query.related(side, projection)) do |values|
          parent_id = values.shift
          yield Related.new(parent_id.freeze, projection.decode(values))
        end
      end

      private

      def decode_projections(projections, values)
        projections.transform_values do |projection|
          present = values.shift
          fields = values.shift(projection.fields.size)
          projection.decode(fields) if present
        end
      end

      def configuration(memory, threads)
        raise ArgumentError, "Expected positive integers for memory_limit_mib and threads" unless [memory, threads].all? { |value| value.is_a?(Integer) && value.positive? }

        config = ::DuckDB::Config.new
        config["memory_limit"] = "#{memory}MiB"
        config["threads"] = threads.to_s
        config["temp_directory"] = File.join(@directory, "spill")
        config["preserve_insertion_order"] = "false"
        config["autoinstall_known_extensions"] = "false"
        config["autoload_known_extensions"] = "false"
        config
      end

      def change_for(table, identifier, kind, indexes)
        headers = @schemas.fetch(table).headers
        fields = indexes.to_s.split(",").map { |index| headers.fetch(index.to_i) }
        Change.new(table, identifier.freeze, kind.to_sym, fields.freeze)
      end

      # The Ruby client's ordinary query result materializes all rows. Copy
      # through a private file so memory stays bounded for full replacements.
      def copy_rows(sql, &)
        @output_id += 1
        path = File.join(@directory, "output-#{@output_id}.csv")
        @connection.query("COPY (#{sql}) TO ? (FORMAT CSV, HEADER false)", path)
        # COPY writes LF between rows. Autodetection could pick up an embedded
        # CRLF in the first quoted ID or projected value instead.
        CSV.open(path, encoding: CSV_ENCODING, row_sep: "\n") do |csv|
          # An Enumerator suspended at #next can outlive this call's ensure.
          @readers << csv
          csv.each(&)
        ensure
          @readers.delete(csv)
        end
      ensure
        FileUtils.rm_f(path)
      end
    end
  end
end
