# frozen_string_literal: true

module Meibo
  module Diff
    module References
      # One declaration drives reference checks, preloading and reverse lookups.
      Link = Data.define(:source, :name, :key, :target, :inverse)
      LINKS = [
        Link.new(:academic_sessions, :parent, :parent_sourced_id, :academic_sessions, :children),
        Link.new(:classes, :school, :school_sourced_id, :organizations, :classes),
        Link.new(:classes, :course, :course_sourced_id, :courses, :classes),
        Link.new(:classes, :terms, :term_sourced_ids, :academic_sessions, nil),
        Link.new(:courses, :organization, :org_sourced_id, :organizations, :courses),
        Link.new(:courses, :school_year, :school_year_sourced_id, :academic_sessions, nil),
        Link.new(:demographics, :user, :sourced_id, :users, :demographic),
        Link.new(:enrollments, :user, :user_sourced_id, :users, :enrollments),
        Link.new(:enrollments, :classroom, :class_sourced_id, :classes, :enrollments),
        Link.new(:enrollments, :school, :school_sourced_id, :organizations, :enrollments),
        Link.new(:organizations, :parent, :parent_sourced_id, :organizations, :children),
        Link.new(:roles, :organization, :org_sourced_id, :organizations, :roles),
        Link.new(:roles, :user, :user_sourced_id, :users, :roles),
        Link.new(:roles, :user_profile, :user_profile_sourced_id, :user_profiles, :roles),
        Link.new(:user_profiles, :user, :user_sourced_id, :users, :user_profiles),
        Link.new(:users, :primary_organization, :primary_org_sourced_id, :organizations, nil),
        Link.new(:users, :agents, :agent_sourced_ids, :users, nil),
        Link.new(:users, :home_classroom, :home_class, :classes, nil)
      ].freeze

      def self.for(schema)
        LINKS.filter_map do |link|
          [link.key, link.target] if link.source == schema.name && schema.model.attribute_names.include?(link.key)
        end.to_h
      end

      def self.resolve(table, name, model)
        direct = LINKS.find { |link| link.source == table && link.name == name && model.attribute_names.include?(link.key) }
        if direct
          kind = model.converters[:list]&.include?(direct.key) ? :list : :one
          return [direct.target, direct.key, kind]
        end

        resolve_inverse(table, name)
      end

      def self.resolve_inverse(table, name)
        inverse = LINKS.find { |link| link.target == table && link.inverse && link.inverse == name }
        raise ArgumentError, "Unknown related collection or record" unless inverse

        [inverse.source, inverse.key, inverse.key == :sourced_id ? :one : :reverse]
      end
    end
  end
end
