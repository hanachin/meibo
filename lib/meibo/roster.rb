# frozen_string_literal: true

require "zip"
require "csv"

module Meibo
  class Roster
    TABLES = {
      file_academic_sessions: :academic_sessions,
      file_classes: :classes,
      file_courses: :courses,
      file_demographics: :demographics,
      file_enrollments: :enrollments,
      file_orgs: :organizations,
      file_roles: :roles,
      file_user_profiles: :user_profiles,
      file_users: :users
    }.freeze

    class << self
      def file_attribute_name_to_data_attribute_name(file_attribute)
        TABLES[file_attribute]
      end

      def from_file(file_path, profile: Meibo.current_profile)
        Reader.open(file_path, profile: profile) do |reader|
          return read_data(reader, profile)
        end
      end

      def from_buffer(io, profile: Meibo.current_profile)
        Reader.open_buffer(io, profile: profile) do |reader|
          return read_data(reader, profile)
        end
      end

      def open(io_or_path, **)
        m = io_or_path.is_a?(IO) ? :from_buffer : :from_file
        roster = public_send(m, io_or_path, **)
        return roster unless block_given?

        Meibo.with_roster(roster) { yield roster }
      end

      private

      def read_data(reader, profile)
        manifest = reader.validated_manifest
        data_attributes = reader.load_bulk_files.transform_keys { |file_attribute| file_attribute_name_to_data_attribute_name(file_attribute) }
        new(manifest_properties: manifest.to_h, profile: profile, **data_attributes).tap(&:check_semantically_consistent)
      end
    end

    attr_reader :profile, :manifest_properties, :academic_sessions, :classes, :courses, :demographics, :enrollments,
                :organizations, :roles, :user_profiles, :users

    def initialize(profile: Meibo.current_profile, manifest_properties: {}, academic_sessions: [], classes: [],
                   courses: [], demographics: [], enrollments: [], organizations: [], roles: [], user_profiles: [], users: [])
      @profile = profile
      @manifest_properties = manifest_properties
      @academic_sessions = profile.data_set_for(:file_academic_sessions).new(academic_sessions, roster: self)
      @classes = profile.data_set_for(:file_classes).new(classes, roster: self)
      @courses = profile.data_set_for(:file_courses).new(courses, roster: self)
      @demographics = profile.data_set_for(:file_demographics).new(demographics, roster: self)
      @enrollments = profile.data_set_for(:file_enrollments).new(enrollments, roster: self)
      @organizations = profile.data_set_for(:file_orgs).new(organizations, roster: self)
      @roles = profile.data_set_for(:file_roles).new(roles, roster: self)
      @user_profiles = profile.data_set_for(:file_user_profiles).new(user_profiles, roster: self)
      @users = profile.data_set_for(:file_users).new(users, roster: self)
    end

    def builder
      Builder.new(roster: self, profile: profile)
    end

    def check_semantically_consistent
      [
        academic_sessions,
        classes,
        courses,
        demographics,
        enrollments,
        organizations,
        roles,
        user_profiles,
        users
      ].each(&:check_semantically_consistent)
    end

    def write_to_buffer(io, create: true)
      Zip::File.open_buffer(io, create:) do |zipfile|
        write(zipfile)
      end
    end

    def write_to_file(path)
      Zip::File.open(path, create: true) do |zipfile|
        write(zipfile)
      end
    end

    private

    def write(zipfile)
      write_manifest(zipfile)
      file_properties.each do |file_attribute, processing_mode|
        filename = Manifest.filename_for(file_attribute)
        if processing_mode.absent?
          zipfile.remove(filename) if zipfile.find_entry(filename)
          next
        end

        klass = profile.data_model_for(file_attribute)
        zipfile.get_output_stream(filename) do |f|
          f.puts klass.header_fields.to_csv
          data_for(file_attribute).each { |row| f.puts row.to_csv(write_converters: klass.write_converters) }
        end
      end
    end

    def write_manifest(zipfile)
      zipfile.get_output_stream(Manifest.filename) do |f|
        f.puts Manifest.header_fields.to_csv
        build_manifest.to_a.each { |row| f.puts row.to_csv }
      end
    end

    def build_manifest = Manifest.new(**profile.manifest_properties, **manifest_properties, **file_properties)

    def data_for(file_attribute)
      public_send(self.class.file_attribute_name_to_data_attribute_name(file_attribute))
    end

    def file_properties
      {
        file_academic_sessions: procesing_mode(academic_sessions),
        file_classes: procesing_mode(classes),
        file_courses: procesing_mode(courses),
        file_demographics: procesing_mode(demographics),
        file_enrollments: procesing_mode(enrollments),
        file_orgs: procesing_mode(organizations),
        file_roles: procesing_mode(roles),
        file_user_profiles: procesing_mode(user_profiles),
        file_users: procesing_mode(users)
      }
    end

    def procesing_mode(data)
      if data.empty?
        ProcessingMode.absent
      else
        ProcessingMode.bulk
      end
    end
  end
end
