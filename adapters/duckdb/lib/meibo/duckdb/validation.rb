# frozen_string_literal: true

module Meibo
  module Diff
    class DuckDBBackend
      class Validation
        def initialize(connection, side, schemas)
          @connection = connection
          @side = side
          @schemas = schemas
        end

        def check(profile)
          @schemas.each_value do |schema|
            References.for(schema).each do |column, target|
              check_reference(schema, column, target)
            end
            check_rows(schema)
          end
          return if profile.allow_duplicate_user_master_identifiers || !@schemas.key?(:users)

          reject_if("Duplicate userMasterIdentifier", <<~SQL)
            SELECT 1 FROM #{@side}_users WHERE m_user_master_identifier IS NOT NULL
            GROUP BY m_user_master_identifier HAVING count(*) > 1
          SQL
        end

        private

        def reject_if(message, sql)
          raise InvalidInput, message if @connection.query("#{sql} LIMIT 1").first
        end

        def check_reference(schema, column, target)
          field = "m_#{column}"
          field = "unnest(#{field})" if schema.model.converters[:list]&.include?(column)
          refs = "SELECT #{field} AS ref FROM #{@side}_#{schema.name}"
          sql = "SELECT 1 FROM (#{refs}) refs"
          if @schemas.key?(target)
            sql += " ANTI JOIN #{@side}_#{target} target ON refs.ref = target.m_sourced_id"
            sql += " AND target.m_type = 'school'" if column == :school_sourced_id
            sql += " AND target.m_type = 'schoolYear'" if column == :school_year_sourced_id
          end
          reject_if("Invalid reference for #{schema.name}.#{column}", "#{sql} WHERE refs.ref IS NOT NULL")
        end

        def check_rows(schema)
          predicate = case schema.name
                      when :courses, :classes then "len(m_subjects) <> len(m_subject_codes)"
                      when :enrollments then "m_primary AND m_role <> 'teacher'"
                      when :organizations
                        "m_type = 'district' AND m_parent_sourced_id IS NOT NULL" unless schema.model == Organization
                      end
          return unless predicate

          reject_if("Invalid #{schema.name} row", "SELECT 1 FROM #{@side}_#{schema.name} WHERE #{predicate}")
        end
      end
    end
  end
end
