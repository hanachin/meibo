# frozen_string_literal: true

module BulkDiff
  # Deterministic synthetic data. No external ZIPs or real identifiers.
  class Fixture
    attr_reader :counts, :profile, :scenario

    def initialize(users, profile, scenario)
      @profile = profile
      @scenario = scenario
      @japanese = profile.oneroster_version == "1.2_JP"
      @quoted = ENV["QUOTED"] == "1"
      @counts = {
        academic_sessions: 1, organizations: users / 1000, courses: users / 100,
        classes: users * 2 / 5, users: users, roles: users, enrollments: users * 10
      }
    end

    def write(path, current:)
      Zip::OutputStream.open(path) do |zip|
        write_manifest(zip)
        counts.each do |table, count|
          key = Meibo::Roster::TABLES.key(table)
          zip.put_next_entry(Meibo::Manifest.filename_for(key))
          header = profile.data_model_for(key).header_fields
          zip.write(header.to_csv)
          write_table(zip, table, count, current, header.size)
        end
      end
    end

    private

    def write_manifest(zip)
      modes = counts.keys.to_h { |table| [Meibo::Roster::TABLES.key(table), "bulk"] }
      manifest = Meibo::Manifest.new(**profile.manifest_properties, **modes)
      zip.put_next_entry(Meibo::Manifest.filename)
      zip.write(Meibo::Manifest.header_fields.to_csv)
      manifest.to_a.each { |row| zip.write(row.to_csv) }
    end

    def write_table(zip, table, count, current, width)
      shift = current && scenario == "mix" && %i[users roles enrollments].include?(table) ? count / 100 : 0
      indexes = (shift...(count + shift))
      indexes = indexes.reverse_each if current
      indexes.each do |index|
        row = record(table, index, current && update?(table, index, shift))
        raise "Wrong width for #{table}" unless row.size == width

        # The generated fields contain no quotes, commas or newlines.
        zip.write(@quoted ? %("#{row.join('","')}"\n) : row.join(",") << "\n")
      end
    end

    def update?(table, index, shift)
      case scenario
      when "mix" then index < 2 * shift
      when "full" then table == :enrollments
      when "skew" then table == :users && index.zero?
      end
    end

    def record(table, index, updated)
      org = "org#{index % counts[:organizations]}"
      case table
      when :academic_sessions then ["year", nil, nil, "2025年度", "schoolYear", "2025-04-01", "2026-03-31", nil, 2025]
      when :organizations then [org, nil, nil, "School#{index}", "school", nil, nil]
      when :courses then ["course#{index}", nil, nil, "year", "Course#{index}", nil, nil, org, nil, nil]
      when :classes then classroom(index, org)
      when :users then user(index, org, updated)
      when :roles then [format("r%06d", index), nil, nil, format("u%06d", index), "primary", "student", start_date(updated), nil, org, nil]
      when :enrollments then enrollment(index, updated)
      end
    end

    def classroom(index, org)
      course = "course#{index % counts[:courses]}"
      fields = ["class#{index}", nil, nil, "Class#{index}", nil, course, nil, "scheduled", nil, org, "year", nil, nil, nil]
      fields << false if @japanese
      fields
    end

    def user(index, org, updated)
      fields = [format("u%06d", index), nil, nil, true, "user#{index}", nil, updated ? "New" : "Given", "Family",
                nil, nil, nil, nil, nil, nil, nil, nil, "master#{index}", "Test", nil, "User", org, nil]
      fields.push("テスト", "ユーザー", nil, nil, nil, nil, nil) if @japanese
      fields
    end

    def enrollment(index, updated)
      person = scenario == "skew" ? 0 : index / 10
      school = person % counts[:organizations]
      slot = ((person / counts[:organizations]) + (index % 10)) % 400
      classroom = (slot * counts[:organizations]) + school
      fields = [format("e%07d", index), nil, nil, "class#{classroom}", "org#{school}", format("u%06d", person),
                "student", false, start_date(updated), nil]
      fields.push("01", true) if @japanese
      fields
    end

    def start_date(updated)
      updated ? "2025-05-01" : "2025-04-01"
    end
  end
end
