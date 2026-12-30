# frozen_string_literal: true

module Meibo
  module Diff
    # Foreign key -> referenced table. List-valued keys are identified by
    # the profile's list converters. Optional columns vary by profile.
    module References
      TABLES = {
        academic_sessions: { parent_sourced_id: :academic_sessions },
        classes: { school_sourced_id: :organizations, course_sourced_id: :courses, term_sourced_ids: :academic_sessions },
        courses: { org_sourced_id: :organizations, school_year_sourced_id: :academic_sessions },
        demographics: { sourced_id: :users },
        enrollments: { user_sourced_id: :users, class_sourced_id: :classes, school_sourced_id: :organizations },
        organizations: { parent_sourced_id: :organizations },
        roles: { org_sourced_id: :organizations, user_sourced_id: :users, user_profile_sourced_id: :user_profiles },
        user_profiles: { user_sourced_id: :users },
        users: { primary_org_sourced_id: :organizations, agent_sourced_ids: :users, home_class: :classes }
      }.freeze

      def self.for(schema)
        TABLES.fetch(schema.name).slice(*schema.model.attribute_names)
      end
    end
  end
end
