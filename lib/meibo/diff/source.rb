# frozen_string_literal: true

require "fileutils"

module Meibo
  module Diff
    class Source
      Snapshot = Data.define(:source, :schemas, :counts)

      def self.validate_profile!(profile)
        supported = [OneRoster::V1_2_1::PROFILE, JapanK12SchoolsProfile::V1::PROFILE, PSEInteroperabilityStandard::V6::PROFILE]
        return if profile.instance_of?(Profile) && supported.any? { |base| compatible?(base, profile) }

        raise NotSupportedError, "Unsupported comparison profile or custom model"
      end

      def self.compatible?(base, profile)
        profile.data_models == base.data_models && profile.data_set == base.data_set &&
          profile.manifest_version == base.manifest_version && profile.oneroster_version == base.oneroster_version
      end
      private_class_method :compatible?

      def initialize(profile, store, directory)
        @profile = profile
        @store = store
        @path = File.join(directory, "input.csv")
      end

      def read(path, side)
        Reader.open(path, profile: @profile) do |reader|
          manifest = reader.validated_manifest
          check_manifest(reader)
          schemas = {}
          counts = {}
          manifest.file_attributes(processing_mode: ProcessingMode.bulk).each do |attribute|
            table = Roster::TABLES.fetch(attribute) { raise NotSupportedError, "Unsupported Bulk table: #{attribute}" }
            extract(reader, attribute) do
              schemas[table] = Schema.new(table, @profile.data_model_for(attribute), @path)
              counts[table] = @store.load_table(side, schemas[table], @path)
              raise InvalidInput, "Empty Bulk table: #{table}" if counts[table].zero?
            end
          end
          @store.validate(side, schemas, @profile)
          return Snapshot.new(manifest.source_system_code || manifest.source_system_name, schemas, counts)
        end
      rescue CSV::MalformedCSVError
        raise InvalidInput, "Malformed CSV in #{side} archive", cause: nil
      end

      private

      # The regular reader permits defaults and takes the last occurrence of a
      # property. Ambiguous input is unsafe when comparing two generations.
      def check_manifest(reader)
        entries = CSV.parse(reader.zipfile.read(Manifest.filename), encoding: CSV_ENCODING)
        raise InvalidInput, "Invalid manifest header" unless entries.shift == Manifest.header_fields

        keys = entries.map(&:first)
        raise InvalidInput, "Invalid manifest properties" unless keys.uniq == keys && (["manifest.version", "oneroster.version"] - keys).empty?

        entries.each do |key, mode, *extra|
          raise InvalidInput, "Invalid manifest row" unless extra.empty?
          raise InvalidInput, "Invalid file mode" if key.start_with?("file.") && !%w[bulk absent].include?(mode)
        end
      end

      def extract(reader, attribute)
        # Never use an archive-supplied path as the destination.
        reader.zipfile.get_input_stream(Manifest.filename_for(attribute)) do |stream|
          File.open(@path, "wb", 0o600) { |file| IO.copy_stream(stream, file) }
        end
        yield
      ensure
        FileUtils.rm_f(@path)
      end
    end
  end
end
