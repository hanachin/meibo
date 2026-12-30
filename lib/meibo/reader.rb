# frozen_string_literal: true

require "csv"
require "zip"

module Meibo
  class Reader
    def self.open(file_path, profile: Meibo.current_profile)
      Zip::File.open(file_path) do |zipfile|
        yield new(zipfile: zipfile, profile: profile)
      end
    end

    def self.open_buffer(io, profile: Meibo.current_profile)
      Zip::File.open_buffer(io) do |zipfile|
        yield new(zipfile: zipfile, profile: profile)
      end
    end

    attr_reader :profile, :zipfile

    def initialize(zipfile:, profile:)
      @profile = profile
      @zipfile = zipfile
    end

    def academic_sessions
      each_academic_session.to_a
    end

    def classes
      each_class.to_a
    end

    def courses
      each_course.to_a
    end

    def demographics
      each_demographic.to_a
    end

    def enrollments
      each_enrollment.to_a
    end

    def organizations
      each_organization.to_a
    end

    def roles
      each_role.to_a
    end

    def users
      each_user.to_a
    end

    def user_profiles
      each_user_profile.to_a
    end

    def each_academic_session(&)
      read_data(:file_academic_sessions, &)
    end

    def each_class(&)
      read_data(:file_classes, &)
    end

    def each_course(&)
      read_data(:file_courses, &)
    end

    def each_demographic(&)
      read_data(:file_demographics, &)
    end

    def each_enrollment(&)
      read_data(:file_enrollments, &)
    end

    def each_organization(&)
      read_data(:file_orgs, &)
    end

    def each_role(&)
      read_data(:file_roles, &)
    end

    def each_user_profile(&)
      read_data(:file_user_profiles, &)
    end

    def each_user(&)
      read_data(:file_users, &)
    end

    def manifest
      @manifest ||= begin
        filename = Meibo::Manifest.filename
        raise CsvFileNotFoundError.new("#{filename} not found", filename: filename) unless file_entry?(filename)

        csv = @zipfile.read(filename)
        Meibo::Manifest.parse(csv)
      end
    end

    def validated_manifest
      begin
        data = manifest
      rescue CsvFileNotFoundError
        raise NotSupportedError, "OneRoster 1.0はサポートしていません"
      rescue StandardError
        raise NotSupportedError, "#{Meibo::Manifest.filename}の読み込みに失敗しました"
      end

      validate_manifest_version(data.manifest_version)
      validate_oneroster_version(data.oneroster_version)
      validate_supported_processing_mode(data)
      validate_absent_files(data.filenames(processing_mode: ProcessingMode.absent))
      validate_bulk_files(data.filenames(processing_mode: ProcessingMode.bulk))

      data
    end

    def load_bulk_files
      bulk_file_attributes = manifest.file_attributes(processing_mode: ProcessingMode.bulk)
      bulk_file_attributes.to_h { |file_attribute| [file_attribute, read_data(file_attribute)&.to_a] }.compact
    end

    def file_entry?(filename)
      @zipfile.get_entry(filename).file?
    rescue Errno::ENOENT
      false
    end

    private

    def validate_absent_files(absent_filenames)
      absent_filenames.each do |absent_filename|
        next unless file_entry?(absent_filename)

        raise NotSupportedError, "#{absent_filename}が存在します"
      end
    end

    def validate_bulk_files(bulk_filenames)
      bulk_filenames.each do |bulk_filename|
        next if file_entry?(bulk_filename)

        raise NotSupportedError, "#{bulk_filename}が存在しません"
      end
    end

    def validate_manifest_version(manifest_version)
      return if manifest_version == profile.manifest_version

      raise NotSupportedError, "manifest.version: #{manifest_version}はサポートしていません"
    end

    def validate_oneroster_version(oneroster_version)
      return if oneroster_version == profile.oneroster_version

      raise NotSupportedError, "oneroster.version: #{oneroster_version}はサポートしていません"
    end

    def validate_supported_processing_mode(manifest)
      return if manifest.file_attributes(processing_mode: ProcessingMode.delta).empty?

      raise NotSupportedError, "DELTAはサポートしていません"
    end

    def read_data(file_attribute, &)
      filename = Manifest.filename_for(file_attribute)
      raise CsvFileNotFoundError.new("#{filename} not found", filename: filename) unless file_entry?(filename)

      csv = @zipfile.read(filename)
      profile.data_model_for(file_attribute)&.parse(csv, &)
    end
  end
end
