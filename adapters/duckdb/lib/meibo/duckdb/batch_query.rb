# frozen_string_literal: true

module Meibo
  module Diff
    class DuckDBBackend
      # Build one query per traversal, irrespective of the Ruby batch size.
      # Relation and field names have already passed the profile allowlist.
      class BatchQuery
        def initialize(table, available)
          @table = table
          @available = available
        end

        def preload(projections)
          columns = ["d.id", "d.kind", "d.fields"]
          joins = []
          unless projections.empty?
            %i[before after].each do |side|
              joins << "LEFT JOIN #{side}_#{@table} s_#{side} ON s_#{side}.m_sourced_id = d.id"
              projections.each_value.with_index do |projection, index|
                add_relation(side, projection, index, joins, columns)
              end
            end
          end
          "SELECT #{columns.join(", ")} FROM changes_#{@table} d #{joins.join(" ")} ORDER BY d.id"
        end

        def related(side, projection)
          fields = projection.fields.map { |field| "t.m_#{field}" }.join(", ")
          target = "#{side}_#{projection.target}"
          return list_query(side, projection.key, fields, target) if projection.kind == :list

          <<~SQL
            SELECT d.id, #{fields}
            FROM changes_#{@table} d
            JOIN #{target} t ON t.m_#{projection.key} = d.id
            ORDER BY d.id, t.m_sourced_id
          SQL
        end

        private

        def add_relation(side, projection, index, joins, columns)
          unless @available.fetch(side).include?(projection.target)
            columns.concat(Array.new(1 + projection.fields.size, "NULL"))
            return
          end

          name = "r_#{side}_#{index}"
          joins << "LEFT JOIN #{side}_#{projection.target} #{name} ON #{name}.m_sourced_id = s_#{side}.m_#{projection.key}"
          # A related record whose requested fields are all NULL still exists.
          columns << "CASE WHEN #{name}.m_sourced_id IS NOT NULL THEN 1 END"
          projection.fields.each { |field| columns << "#{name}.m_#{field}" }
        end

        def list_query(side, key, fields, target)
          <<~SQL
            SELECT links.id, #{fields}
            FROM (
              SELECT d.id, unnest(s.m_#{key}) AS ref, generate_subscripts(s.m_#{key}, 1) AS ordinal
              FROM changes_#{@table} d
              JOIN #{side}_#{@table} s ON s.m_sourced_id = d.id
            ) links JOIN #{target} t ON t.m_sourced_id = links.ref
            ORDER BY links.id, links.ordinal
          SQL
        end
      end
    end
  end
end
