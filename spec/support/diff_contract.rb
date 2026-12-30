# frozen_string_literal: true

require_relative "comparison_archives"
require_relative "batch_contract"

RSpec.shared_examples "a Bulk comparison backend" do
  it_behaves_like "batched comparison results"

  it "ignores row order, keeps zeroes in IDs and reports only changed header names in CSV order" do
    old = users(user("01"), user("02"), user("1"))
    current = users(user("1", given_name: "新", email: "test@example.test"), user("01"), user("03"))
    compare(old, current) do |diff|
      expect(diff).not_to be_on_hold
      expect(diff.each_change.map(&:to_h)).to eq([
                                                   { table: :users, id: "02", kind: :removed_candidate, fields: [] },
                                                   { table: :users, id: "03", kind: :added, fields: [] },
                                                   { table: :users, id: "1", kind: :updated, fields: %w[givenName email] }
                                                 ])
      stats = diff.summary.fetch(:users)
      expect(stats.before_count).to eq(3)
      expect(stats.after_count).to eq(3)
      expect(stats.matched_count).to eq(2)
      expect(stats.before_match_rate).to eq(2.0 / 3)
      expect(stats.added_count).to eq(1)
      expect(stats.removed_candidate_count).to eq(1)
      expect(stats.updated_count).to eq(1)
    end
  end

  it "compares every table independently, even when users and demographics share an ID" do
    old = files_for(roster_rows)
    current = roster_rows.transform_values { |rows| rows.map { |row| row.merge(status: "active") } }
    compare(old, files_for(current)) do |diff|
      expect(diff.each_change.map(&:table)).to eq(Meibo::Roster::TABLES.values.sort)
      expect(diff.each_change.map(&:fields).uniq).to eq([["status"]])
      expect(diff.each_change(table: :users).map(&:id)).to eq(["001"])
      expect(diff.each_change(table: :demographics).map(&:id)).to eq(["001"])
    end
  end

  it "normalizes empty fields, NULL, timestamps and list whitespace while preserving list order" do
    old = users(user(grades: "1, 2", email: "NULL", date_last_modified: "2026-01-01T09:00:00+09:00"))
    current = users(user(grades: "1,2", email: "", date_last_modified: "2026-01-01T00:00:00Z"))
    expect(compare(old, current) { |diff| diff.each_change.to_a }).to be_empty
    current = users(user(grades: "2,1", date_last_modified: "2026-01-01T00:00:00Z"))
    expect(compare(old, current) { |diff| diff.each_change.map(&:fields) }).to eq([["grades"]])
  end

  it "compares timestamps with an hour offset and lowercase ISO delimiters as the same instant" do
    old = users(user(date_last_modified: "2025-01-01T09:00:00+09"))
    current = users(user(date_last_modified: "2025-01-01t00:00:00z"))
    expect(compare(old, current) { |diff| diff.each_change.to_a }).to be_empty
  end

  it "rejects trailing data on calendar dates and impossible timestamps before yielding" do
    rows = roster_rows
    rows[:file_academic_sessions].first[:start_date] = "2025-04-01invalid"
    [files_for(rows), users(user(date_last_modified: "2025-02-29T09:00:00Z"))].each do |bad|
      expect { compare({}, bad) { raise "partial output" } }.to raise_error(Meibo::Diff::InvalidInput)
    end
  end

  it "compares school years numerically, including surrounding whitespace" do
    rows = roster_rows
    rows[:file_academic_sessions].first[:school_year] = "\t02025\t"
    expect(compare(files_for(roster_rows), files_for(rows)) { |diff| diff.each_change.to_a }).to be_empty
  end

  it "keeps embedded CRLFs in the first output ID and selected fields" do
    previous = users(user("a\r\nb"), user("c"))
    current = users(user("a\r\nb", agent_sourced_ids: "c"), user("c", given_name: "New\r\nName"))
    compare(previous, current) do |diff|
      expect(diff.each_change.first.id).to eq("a\r\nb")
      args = { from: :users, relation: :agents, side: :after, fields: [:given_name] }
      expect(diff.each_related_batch(**args).first.first.record).to eq(given_name: "New\r\nName")
    end
  end

  it "compares extensions without putting values or delimiters into the change format" do
    key = "metadata.example,custom"
    old = users(user("a,\"b", key => "01", password: "secret"), extensions: [key])
    current = users(user("a,\"b", key => "02", password: "new-secret"), extensions: [key])
    result = compare(old, current) { |diff| diff.each_change.first }
    expect(result.id).to eq("a,\"b")
    expect(result.fields).to eq(["password", key])
    expect(result.inspect).not_to include("secret")
  end

  it "holds omitted files instead of interpreting them as mass deletions" do
    roster = files_for(roster_rows)
    compare(roster, roster.except(:file_demographics)) do |diff|
      expect(diff).to be_on_hold
      expect(diff.summary[:demographics].hold_reason).to eq(:absent)
      expect(diff.summary[:demographics].removed_candidate_count).to be_nil
      expect(diff.summary[:demographics].after_count).to be_nil
      expect(diff.each_change.to_a).to be_empty
    end
    compare({}, {}) do |diff|
      expect(diff.each_change.to_a).to be_empty
      expect(diff.each_change(table: :users).to_a).to be_empty
      expect { diff.each_change(table: :typo).to_a }.to raise_error(ArgumentError)
    end
  end

  it "holds a table when its extension columns change" do
    compare(users(user), users(user, extensions: ["metadata.extra"])) do |diff|
      expect(diff.summary[:users].hold_reason).to eq(:schema_changed)
      expect(diff.each_change.to_a).to be_empty
    end
  end

  it "holds unconfirmed, incomplete and incompatible scopes" do
    policies = {
      source_changed: { after: scope[:after].merge(source: "other") },
      coverage_changed: { after: scope[:after].merge(coverage: "other") },
      unconfirmed_ids: { stable_ids: [] },
      incomplete: { before: scope[:before].merge(complete: []) },
      low_overlap: { minimum_overlap: { users: 0.75 } }
    }
    policies.each do |reason, options|
      compare(users(user), users(user, user("002")), scope: scope.merge(options)) do |diff|
        expect(diff.summary[:users].hold_reason).to eq(reason)
        expect(diff.summary[:users].after_match_rate).to eq(0.5)
        expect(diff.each_change.to_a).to be_empty
      end
    end
  end

  it "guards against a change in manifest source or wholesale ID reissue" do
    archive = bulk_archive(users(user), properties: { source_system_code: "other" })
    expect(compare(users(user), archive) { |diff| diff.summary[:users].hold_reason }).to eq(:source_changed)
    expect(compare(users(user), users(user("002"))) { |diff| diff.summary[:users].hold_reason }).to eq(:low_overlap)
  end

  it "does not allow deferred enumeration after the comparison closes" do
    result = compare(users(user), users(user(username: "X")), &:each_change)
    expect { result.to_a }.to raise_error(Meibo::Error, /closed/)
  end

  it "does not swallow an exception raised by the consumer or leak temporary files" do
    Dir.mktmpdir do |dir|
      allow(Dir).to receive(:tmpdir).and_return(dir)
      expect { compare(users(user), users(user)) { raise "consumer failed" } }.to raise_error(RuntimeError, "consumer failed")
      expect(Dir.children(dir)).to be_empty
    end
  end

  it "rejects an invalid scope, unknown backend or unrecognized profile" do
    base = Meibo.default_profile
    custom = Meibo::Profile.new(builders: base.builders, data_models: base.data_models.merge(file_users: Class.new(Meibo::User)), data_set: base.data_set)
    expect { compare({}, {}, scope: scope.merge(stable_ids: [:typo]), &:summary) }.to raise_error(ArgumentError)
    expect { compare({}, {}, backend: :unknown, &:summary) }.to raise_error(ArgumentError)
    expect { compare({}, {}, profile: custom, &:summary) }.to raise_error(Meibo::NotSupportedError)
  end

  it "rejects Delta, contradictory manifests and unsupported tables" do
    [
      bulk_archive(users(user), properties: { file_users: "delta" }),
      bulk_archive(users(user), properties: { file_users: "absent" }),
      bulk_archive({}, properties: { file_users: "bulk" }),
      bulk_archive({ file_categories: "sourcedId\n01\n" })
    ].each do |bad|
      expect { compare({}, bad, &:summary) }.to raise_error(Meibo::NotSupportedError)
    end
  end

  it "does not silently skip a misspelled processing mode" do
    bad = bulk_archive(users(user), properties: { file_users: "bulkk" })
    expect { compare(users(user), bad, &:summary) }.to raise_error(Meibo::Diff::InvalidInput)
  end

  it "uses the profile's converters without constructing roster models" do
    old = users(user)
    current = users(user(enabled_user: false))
    allow(Meibo::User).to receive(:new).and_call_original
    expect(compare(old, current) { |diff| diff.each_change.map(&:fields) }).to eq([["enabledUser"]])
    expect(Meibo::User).not_to have_received(:new)
  end

  it "rejects malformed headers, duplicate or missing keys, empty Bulk tables and invalid CSV values" do
    header = Meibo::User.header_fields.to_csv
    [
      users(user("1"), user("1")), users(user(nil)), users(user("NULL")), users(user(enabled_user: "invalid")),
      users(user, extensions: ["username"]), users(user(user_ids: "invalid")), { file_users: header },
      { file_users: "#{header}incomplete\n" }, { file_users: "#{header}\"invalid" }
    ].each do |bad|
      expect { compare(users(user), bad, &:summary) }.to raise_error(Meibo::Diff::InvalidInput)
    end
    expect { compare(users(user), { file_users: header.downcase }, &:summary) }.to raise_error(Meibo::MissingHeaderFieldsError)
    expect { compare(users(user), { file_users: Meibo::User.header_fields.reverse.to_csv }, &:summary) }.to raise_error(Meibo::ScrambledHeaderFieldsError)
  end

  it "rejects blank records, trailing delimiters and stray quotes in otherwise valid tables" do
    csv = users(user).fetch(:file_users)
    ["#{csv}\n", "#{csv.chomp},\n", csv.sub("Test", 'Te"st')].each do |input|
      expect { compare({}, { file_users: input }) { raise "partial output" } }.to raise_error(Meibo::Diff::InvalidInput)
    end
  end

  it "checks fully quoted CRLF records including commas and empty fields" do
    original = users(user(grades: "1,2"))
    quoted = CSV.parse(original.fetch(:file_users)).map { |row| row.to_csv(force_quotes: true, row_sep: "\r\n") }.join
    expect(compare(original, { file_users: quoted }) { |diff| diff.each_change.to_a }).to be_empty

    extra = %(#{quoted.chomp},""\r\n)
    expect { compare(original, { file_users: extra }, &:summary) }.to raise_error(Meibo::Diff::InvalidInput)
  end

  it "cleans up the job directory on a full temporary volume" do
    Dir.mktmpdir do |dir|
      allow(Dir).to receive(:tmpdir).and_return(dir)
      allow(IO).to receive(:copy_stream).and_raise(Errno::ENOSPC)
      expect { compare(users(user), {}) { raise "partial output" } }.to raise_error(Errno::ENOSPC)
      expect(Dir.children(dir)).to be_empty
    end
  end

  it "checks references and constraints on both snapshots before exposing any changes" do
    [
      [:file_classes, { term_sourced_ids: "year,missing" }], [:file_courses, { subjects: "subject" }],
      [:file_users, { agent_sourced_ids: "001,missing" }], [:file_enrollments, { primary: true }],
      [:file_enrollments, { class_sourced_id: "missing" }], [:file_orgs, { type: "district" }],
      [:file_roles, { user_profile_sourced_id: "missing" }], [:file_academic_sessions, { type: "term" }]
    ].each do |key, change|
      rows = roster_rows
      rows.fetch(key).first.merge!(change)
      expect { compare(files_for(rows), files_for(roster_rows)) { raise "partial output" } }.to raise_error(Meibo::Diff::InvalidInput)
    end
    expect { compare(users(user), users(user(primary_org_sourced_id: "missing"))) { raise "partial output" } }.to raise_error(Meibo::Diff::InvalidInput)
  end

  it "respects profile-wide userMasterIdentifier uniqueness, ignoring blank values" do
    base = Meibo.default_profile
    strict = Meibo::Profile.new(builders: base.builders, data_models: base.data_models, data_set: base.data_set,
                                allow_duplicate_user_master_identifiers: false)
    duplicate = users(user("1", user_master_identifier: "A"), user("2", user_master_identifier: "A"))
    expect { compare(duplicate, duplicate, profile: strict, &:summary) }.to raise_error(Meibo::Diff::InvalidInput)
    expect(compare(duplicate, duplicate, &:on_hold?)).to be(false)
    blank = users(user("1"), user("2"))
    expect(compare(blank, blank, profile: strict, &:on_hold?)).to be(false)
  end

  [Meibo::JapanK12SchoolsProfile::V1::PROFILE, Meibo::PSEInteroperabilityStandard::V6::PROFILE].each do |profile|
    it "detects a change to metadata.jp.shussekiNo for #{profile.data_model_for(:file_enrollments)}" do
      rows = roster_rows
      rows[:file_enrollments].first[:shusseki_no] = "01"
      old = files_for(rows, profile: profile)
      rows[:file_enrollments].first[:shusseki_no] = "02"
      compare(old, files_for(rows, profile: profile), profile: profile) do |diff|
        expect(diff.each_change.map(&:fields)).to eq([["metadata.jp.shussekiNo"]])
      end
    end
  end
  it "checks profile-specific home classes, district parents and mandatory primary flags" do
    profile = Meibo::PSEInteroperabilityStandard::V6::PROFILE
    [[:file_users, { home_class: "missing" }], [:file_users, { given_name: "ﾃｽﾄ" }],
     [:file_users, { grades: "P1,Z9" }], [:file_enrollments, { primary: nil }]].each do |key, change|
      rows = roster_rows
      rows.fetch(key).first.merge!(change)
      expect { compare({}, files_for(rows, profile: profile), profile: profile, &:summary) }.to raise_error(Meibo::Diff::InvalidInput)
    end
    rows = roster_rows
    rows[:file_orgs] << { sourced_id: "other", name: "District", type: "district", parent_sourced_id: "org" }
    expect { compare({}, files_for(rows, profile: profile), profile: profile, &:summary) }.to raise_error(Meibo::Diff::InvalidInput)
  end
end
