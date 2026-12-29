# frozen_string_literal: true

require "tempfile"
require "tmpdir"

RSpec.describe Meibo::Roster do
  let(:roster_io) { StringIO.new }

  before do
    profile = Meibo::Profiles["OneRoster Japan Profile 第2版"]
    roster = described_class.new(profile: profile)
    builder = roster.builder
    school_year_academic_session = builder.build_academic_session(school_year: 2022)
    organization = builder.build_organization(
      name: "小学校",
      type: Meibo::JapanProfile::V1_2::Organization::TYPES[:school],
      identifier: "B101200000019"
    )
    course = organization.build_course(
      title: "2022年度",
      school_year: school_year_academic_session
    )
    classroom = course.build_classroom(
      title: "1年1組",
      grades: ["P1"], # TODO: 定数化
      terms: [school_year_academic_session],
      class_type: Meibo::JapanProfile::V1_2::Classroom::TYPES[:homeroom]
    )
    user = organization.build_user(
      username: "john.doe@example.com",
      given_name: "John",
      family_name: "Doe"
    )
    user.build_demographic(sex: Meibo::JapanProfile::V1_2::Demographic::SEX[:male])
    user_profile = user.build_profile(
      profile_type: "example",
      vendor_id: "example",
      credential_type: "example",
      username: "example"
    )
    organization.build_role(
      user: user,
      user_profile: user_profile,
      role: Meibo::Role::ROLES[:student],
      role_type: Meibo::Role::TYPES[:primary]
    )
    classroom.build_enrollment(
      user: user,
      role: Meibo::JapanProfile::V1_2::Enrollment::ROLES[:student]
    )
    roster.write_to_buffer(roster_io)
  end

  describe "#write_to_file" do
    it "creates a readable roster at a new path" do
      profile = Meibo::Profiles["OneRoster Japan Profile 第2版"]
      roster = described_class.from_buffer(roster_io, profile: profile)

      Dir.mktmpdir do |directory|
        path = File.join(directory, "roster.zip")
        roster.write_to_file(path)

        imported_roster = described_class.from_file(path, profile: profile)
        expect(imported_roster.users.map(&:to_h)).to eq(roster.users.map(&:to_h))
        expect(imported_roster.organizations.map(&:to_h)).to eq(roster.organizations.map(&:to_h))
      end
    end

    it "writes a readable roster to an existing empty file" do
      profile = Meibo::Profiles["OneRoster Japan Profile 第2版"]
      roster = described_class.from_buffer(roster_io, profile: profile)

      Tempfile.create(["roster", ".zip"]) do |file|
        roster.write_to_file(file.path)

        imported_roster = described_class.from_file(file.path, profile: profile)
        expect(imported_roster.users.map(&:to_h)).to eq(roster.users.map(&:to_h))
      end
    end

    it "updates an existing archive without removing unrelated entries" do
      profile = Meibo::Profiles["OneRoster Japan Profile 第2版"]
      roster = described_class.from_buffer(roster_io, profile: profile)

      Dir.mktmpdir do |directory|
        path = File.join(directory, "roster.zip")
        Zip::File.open(path, create: true) do |zipfile|
          zipfile.get_output_stream("note.txt") { |file| file.write("preserved") }
          zipfile.get_output_stream("users.csv") { |file| file.write("outdated") }
        end
        roster.write_to_file(path)

        imported_roster = described_class.from_file(path, profile: profile)
        expect(imported_roster.users.map(&:to_h)).to eq(roster.users.map(&:to_h))
        Zip::File.open(path) { |zipfile| expect(zipfile.read("note.txt")).to eq("preserved") }
      end
    end

    it "removes stale CSV entries that are now absent without removing unrelated entries" do
      profile = Meibo::Profiles["OneRoster Japan Profile 第2版"]
      roster = described_class.from_buffer(roster_io, profile: profile)
      replacement = described_class.new(
        profile: profile,
        manifest_properties: roster.manifest_properties,
        academic_sessions: roster.academic_sessions.to_a,
        classes: roster.classes.to_a,
        courses: roster.courses.to_a,
        enrollments: roster.enrollments.to_a,
        organizations: roster.organizations.to_a,
        roles: roster.roles.to_a,
        user_profiles: roster.user_profiles.to_a,
        users: roster.users.to_a
      )

      Dir.mktmpdir do |directory|
        path = File.join(directory, "roster.zip")
        roster.write_to_file(path)
        Zip::File.open(path) do |zipfile|
          expect(zipfile.find_entry("demographics.csv")).not_to be_nil
          zipfile.get_output_stream("note.txt") { |file| file.write("preserved") }
        end

        replacement.write_to_file(path)

        Zip::File.open(path) do |zipfile|
          manifest = Meibo::Manifest.parse(zipfile.read("manifest.csv"))
          expect(manifest.file_demographics).to eq("absent")
          expect(zipfile.find_entry("demographics.csv")).to be_nil
          expect(zipfile.read("note.txt")).to eq("preserved")
        end
        imported_roster = described_class.from_file(path, profile: profile)
        expect(imported_roster.demographics).to be_empty
        expect(imported_roster.users.map(&:to_h)).to eq(roster.users.map(&:to_h))
      end
    end
  end

  describe "userMasterIdentifier validation when reading" do
    let(:profile) do
      base_profile = Meibo.current_profile
      Meibo::Profile.new(
        builders: base_profile.builders,
        data_models: base_profile.data_models,
        data_set: base_profile.data_set,
        manifest_properties: base_profile.manifest_properties,
        allow_duplicate_user_master_identifiers: false
      )
    end

    let(:duplicate_roster_io) do
      users = build_list(:meibo_user, 2, user_master_identifier: "foo", enabled_user: true)
      roster = build(:meibo_roster, users: users)
      StringIO.new.tap { |io| roster.write_to_buffer(io) }
    end

    it "allows duplicate values from a buffer by default" do
      expect(described_class.from_buffer(duplicate_roster_io).users.count).to eq(2)
    end

    it "rejects duplicate values from a buffer with the configured profile" do
      expect do
        described_class.from_buffer(duplicate_roster_io, profile: profile)
      end.to raise_error(Meibo::Error, "userMasterIdentifierが重複しています")
    end

    it "allows duplicate values from a file by default" do
      Tempfile.create(["roster", ".zip"]) do |file|
        file.binmode
        file.write(duplicate_roster_io.string)
        file.flush

        expect(described_class.from_file(file.path).users.count).to eq(2)
      end
    end

    it "rejects duplicate values from a file with the configured profile" do
      Tempfile.create(["roster", ".zip"]) do |file|
        file.binmode
        file.write(duplicate_roster_io.string)
        file.flush

        expect do
          described_class.from_file(file.path, profile: profile)
        end.to raise_error(Meibo::Error, "userMasterIdentifierが重複しています")
      end
    end

    it "uses the current profile when reading a roster" do
      Meibo.with_profile(profile) do
        expect do
          described_class.from_buffer(duplicate_roster_io)
        end.to raise_error(Meibo::Error, "userMasterIdentifierが重複しています")
      end
    end
  end

  it "works good" do
    roster = described_class.from_buffer(roster_io, profile: Meibo::Profiles["OneRoster Japan Profile 第2版"])

    academic_sessions = *roster.academic_sessions
    start_date = Date.new(2022, 4, 1)
    end_date = Date.new(2023, 3, 31)
    case academic_sessions
    in [
      {
        sourced_id: school_year_sourced_id,
        title: "2022年度",
        type: "schoolYear",
        start_date: ^start_date,
        end_date: ^end_date,
        parent_sourced_id: NilClass,
        school_year: 2022
      }
    ]
    end

    organizations = *roster.organizations
    case organizations
    in [
      {
        sourced_id: org_sourced_id,
        name: "小学校",
        type: "school",
        identifier: "B101200000019",
        parent_sourced_id: NilClass
      }
    ]
    end

    courses = *roster.courses
    case courses
    in [
      {
        sourced_id: course_sourced_id,
        school_year_sourced_id: ^school_year_sourced_id,
        title: "2022年度",
        course_code: nil,
        grades: [],
        org_sourced_id: ^org_sourced_id,
        subjects: [],
        subject_codes: []
      }
    ]
    end

    classes = *roster.classes
    case classes
    in [
      {
        sourced_id: classroom_sourced_id,
        title: "1年1組",
        grades: ["P1"],
        course_sourced_id: ^course_sourced_id,
        class_code: NilClass,
        class_type: "homeroom",
        location: NilClass,
        school_sourced_id: ^org_sourced_id,
        term_sourced_ids: [^school_year_sourced_id],
        subjects: [],
        subject_codes: [],
        periods: [],
        special_needs: NilClass
      }
    ]
    end

    users = *roster.users
    case users
    in [
      {
        sourced_id: user_sourced_id,
        enabled_user: true,
        username: "john.doe@example.com",
        user_ids: [],
        given_name: "John",
        family_name: "Doe",
        middle_name: NilClass,
        identifier: NilClass,
        email: NilClass,
        sms: NilClass,
        phone: NilClass,
        agent_sourced_ids: [],
        grades: [],
        password: NilClass,
        user_master_identifier: NilClass,
        preferred_given_name: NilClass,
        preferred_middle_name: NilClass,
        preferred_family_name: NilClass,
        primary_org_sourced_id: org_sourced_id,
        kana_given_name: NilClass,
        kana_family_name: NilClass,
        kana_middle_name: NilClass,
        home_class: NilClass
      }
    ]
    end

    demographics = *roster.demographics
    case demographics
    in [
      {
        sourced_id: ^user_sourced_id,
        birth_date: NilClass,
        sex: "male",
        american_indian_or_alaska_native: NilClass,
        asian: NilClass,
        black_or_african_american: NilClass,
        native_hawaiian_or_other_pacific_islander: NilClass,
        white: NilClass,
        demographic_race_two_or_more_races: NilClass,
        hispanic_or_latino_ethnicity: NilClass,
        country_of_birth_code: NilClass,
        state_of_birth_abbreviation: NilClass,
        city_of_birth: NilClass,
        public_school_residence_status: NilClass
      }
    ]
    end

    user_profiles = *roster.user_profiles
    case user_profiles
    in [
      {
        sourced_id: user_profile_sourced_id,
        user_sourced_id: ^user_sourced_id,
        profile_type: "example",
        vendor_id: "example",
        application_id: nil,
        description: NilClass,
        credential_type: "example",
        username: "example",
        password: NilClass
      }
    ]
    end

    roles = *roster.roles
    case roles
    in [
      {
        sourced_id: String,
        user_sourced_id: ^user_sourced_id,
        role_type: "primary",
        role: "student",
        begin_date: NilClass,
        end_date: NilClass,
        org_sourced_id: ^org_sourced_id,
        user_profile_sourced_id: ^user_profile_sourced_id
      }
    ]
    end

    enrollments = *roster.enrollments
    case enrollments
    in [
      {
        sourced_id: String,
        class_sourced_id: ^classroom_sourced_id,
        school_sourced_id: ^org_sourced_id,
        user_sourced_id: ^user_sourced_id,
        role: "student",
        begin_date: NilClass,
        end_date: NilClass,
        shusseki_no: NilClass,
        public_flg: NilClass
      }
    ]
    end

    Meibo.with_roster(roster) do
      # make sure relation methods works
      academic_sessions[0].collection
      academic_sessions[0].parent
      academic_sessions[0].children
      classes[0].collection
      classes[0].course
      classes[0].school
      classes[0].terms
      classes[0].enrollments
      courses[0].collection
      courses[0].classes
      courses[0].organization
      courses[0].school_year
      demographics[0].collection
      demographics[0].user
      enrollments[0].collection
      enrollments[0].classroom
      enrollments[0].school
      enrollments[0].user
      organizations[0].collection
      organizations[0].parent
      organizations[0].children
      organizations[0].enrollments
      organizations[0].classes
      organizations[0].courses
      organizations[0].roles
      roles[0].collection
      roles[0].organization
      roles[0].user
      roles[0].user_profile
      user_profiles[0].collection
      user_profiles[0].user
      user_profiles[0].role
      users[0].collection
      users[0].agents
      users[0].demographic
      users[0].enrollments
      users[0].primary_organization
      users[0].roles
      users[0].user_profiles

      # lineno
      expect(academic_sessions[0].lineno).to be_a(Integer)
      expect(classes[0].lineno).to be_a(Integer)
      expect(courses[0].lineno).to be_a(Integer)
      expect(demographics[0].lineno).to be_a(Integer)
      expect(enrollments[0].lineno).to be_a(Integer)
      expect(organizations[0].lineno).to be_a(Integer)
      expect(roles[0].lineno).to be_a(Integer)
      expect(user_profiles[0].lineno).to be_a(Integer)
      expect(users[0].lineno).to be_a(Integer)
    end
  end
end
