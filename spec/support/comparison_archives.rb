# frozen_string_literal: true

require "tmpdir"
require_relative "bulk_archive"

module ComparisonArchives
  include BulkArchive

  def scope
    generation = { source: "test", coverage: "district-a", complete: Meibo::Roster::TABLES.values }
    { before: generation, after: generation, stable_ids: Meibo::Roster::TABLES.values }
  end

  def compare(before, after, profile: Meibo.default_profile, **options, &)
    options = { backend: backend, scope: scope }.merge(options)
    Dir.mktmpdir do |directory|
      paths = [before, after].each_with_index.map do |files, index|
        path = File.join(directory, "#{index}.zip")
        archive = files.is_a?(Hash) ? bulk_archive(files, profile: profile) : files
        File.binwrite(path, archive.string)
        path
      end
      Meibo::Diff.compare(*paths, profile: profile, **options, &)
    end
  end

  def user(identifier = "001", **fields)
    { sourced_id: identifier, username: "test", given_name: "Test", family_name: "User", enabled_user: true }.merge(fields)
  end

  def users(*rows, extensions: [])
    { file_users: table_csv(Meibo::User, rows, extensions: extensions) }
  end

  def roster_rows
    {
      file_academic_sessions: [{ sourced_id: "year", title: "2025年度", type: "schoolYear", school_year: "2025",
                                 start_date: "2025-04-01", end_date: "2026-03-31" }],
      file_orgs: [{ sourced_id: "org", name: "School", type: "school" }],
      file_courses: [{ sourced_id: "course", title: "Test", org_sourced_id: "org", school_year_sourced_id: "year" }],
      file_classes: [{ sourced_id: "class", title: "Test", class_type: "scheduled", school_sourced_id: "org",
                       course_sourced_id: "course", term_sourced_ids: "year" }],
      file_users: [user(user_master_identifier: "one", preferred_given_name: "Test", preferred_family_name: "User",
                        kana_given_name: "テスト", kana_family_name: "ユーザー")],
      file_demographics: [{ sourced_id: "001", birth_date: "2011-04-01" }],
      file_enrollments: [{ sourced_id: "e", user_sourced_id: "001", class_sourced_id: "class",
                           school_sourced_id: "org", role: "student", primary: false }],
      file_roles: [{ sourced_id: "r", role_type: "primary", role: "student", org_sourced_id: "org",
                     user_sourced_id: "001", user_profile_sourced_id: "p" }],
      file_user_profiles: [{ sourced_id: "p", user_sourced_id: "001", username: "test", profile_type: "app",
                             vendor_id: "vendor", credential_type: "test" }]
    }
  end

  def files_for(rows, profile: Meibo.default_profile)
    rows.to_h { |key, records| [key, table_csv(profile.data_model_for(key), records)] }
  end
end
