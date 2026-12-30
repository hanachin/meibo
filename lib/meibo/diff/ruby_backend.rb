# frozen_string_literal: true

module Meibo
  module Diff
    # Small inputs and reference results for optimized backends.
    class RubyBackend
      def initialize(_directory)
        @rows = { before: {}, after: {} }
        @changes = {}
      end

      def load_table(side, schema, path)
        rows = @rows.fetch(side)[schema.name] = {}
        CSV.open(path, encoding: CSV_ENCODING) do |csv|
          csv.shift
          csv.each.with_index(2) do |fields, line|
            row = schema.parse(fields, line)
            id = row.fetch(:sourced_id)
            raise InvalidInput, "Duplicate sourcedId in #{schema.name} at row #{line}" if rows.key?(id)

            rows[id] = row
          end
        end
        rows.size
      end

      def validate(side, schemas, profile)
        tables = @rows.fetch(side)
        schemas.each_value do |schema|
          references = References.for(schema)
          tables.fetch(schema.name).each_value do |row|
            validate_references(tables, schema.name, row, references)
            validate_row(schema, row)
          end
        end
        return if profile.allow_duplicate_user_master_identifiers

        identifiers = tables.fetch(:users, {}).each_value.filter_map { |user| user[:user_master_identifier] }
        raise InvalidInput, "Duplicate userMasterIdentifier" unless identifiers.uniq.size == identifiers.size
      end

      def match_count(table)
        (@rows[:before].fetch(table).keys & @rows[:after].fetch(table).keys).size
      end

      def compare(schema)
        table = schema.name
        before = @rows[:before].fetch(table)
        after = @rows[:after].fetch(table)
        changes = build_changes(schema, before, after)
        @changes[table] = changes
        changes.count { |change| change.kind == :updated }
      end

      def each_change(table, &)
        @changes.fetch(table).each(&)
      end

      def each_preloaded(table, projections)
        each_change(table) do |change|
          yield change, lookup(:before, change, projections), lookup(:after, change, projections)
        end
      end

      def each_related(table, side, projection, &)
        rows = @rows.fetch(side)
        target = rows.fetch(projection.target, {})
        if projection.kind == :list
          each_change(table) do |change|
            ids = rows.dig(table, change.id, projection.key)
            ids&.each { |id| yield Related.new(change.id, projection.project(target.fetch(id))) }
          end
        else
          each_child(table, target, projection, &)
        end
      end

      def close
        @changes.clear
        @rows.clear
      end

      private

      def each_child(table, target, projection)
        changed = @changes.fetch(table).to_set(&:id)
        children = target.each_value.select { |row| changed.include?(row[projection.key]) }
        children.sort_by! { |row| [row.fetch(projection.key), row.fetch(:sourced_id)] }
        children.each { |row| yield Related.new(row.fetch(projection.key).freeze, projection.project(row)) }
      end

      def lookup(side, change, projections)
        row = @rows.dig(side, change.table, change.id)
        projections.transform_values do |projection|
          key = row&.fetch(projection.key)
          projection.project(@rows.dig(side, projection.target, key)) if key
        end
      end

      def build_changes(schema, before, after)
        table = schema.name
        (before.keys | after.keys).sort.filter_map do |id|
          if !before.key?(id)
            Change.new(table, id.freeze, :added, [].freeze)
          elsif !after.key?(id)
            Change.new(table, id.freeze, :removed_candidate, [].freeze)
          else
            fields = schema.changed_fields(before[id], after[id])
            Change.new(table, id.freeze, :updated, fields.freeze) unless fields.empty?
          end
        end
      end

      def validate_references(tables, name, row, references)
        references.each do |column, target|
          Array(row.fetch(column)).each do |id|
            parent = tables.dig(target, id)
            raise InvalidInput, "Missing reference for #{name}.#{column}" unless parent
            raise InvalidInput, "Expected school in #{name}" if column == :school_sourced_id && parent[:type] != "school"
            raise InvalidInput, "Expected school year in #{name}" if column == :school_year_sourced_id && parent[:type] != "schoolYear"
          end
        end
      end

      def validate_row(schema, row)
        case schema.name
        when :classes, :courses
          raise InvalidInput, "Mismatched subjects and subjectCodes" unless row[:subjects].size == row[:subject_codes].size
        when :enrollments
          raise InvalidInput, "Only teachers may be primary" if row[:primary] && row[:role] != "teacher"
        when :organizations
          return if schema.model == Organization

          raise InvalidInput, "A district cannot have a parent" if row[:type] == "district" && row[:parent_sourced_id]
        end
      end
    end
  end
end
