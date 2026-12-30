# frozen_string_literal: true

require "tmpdir"
require_relative "../support/bulk_archive"

RSpec.describe Meibo::Roster do
  include BulkArchive

  let(:user_class) do
    Class.new(Meibo::User) do
      attr_reader :label

      def self.parse(csv, &)
        super(csv.gsub("alias@example.test", "parsed@example.test"), &)
      end

      def initialize(**attributes)
        super
        @label = "#{sourced_id}/#{username}"
      end
    end
  end

  let(:set_class) do
    Class.new(Meibo::UserSet) do
      attr_reader :checked

      def check_semantically_consistent
        super
        @checked = true
      end
    end
  end

  let(:profile) do
    base = Meibo.default_profile
    Meibo::Profile.new(builders: base.builders, manifest_properties: base.manifest_properties,
                       data_models: base.data_models.merge(file_users: user_class),
                       data_set: base.data_set.merge(file_users: set_class))
  end

  def archive(enabled: "true")
    user = { username: "alias@example.test", enabled_user: "true", given_name: "Test", family_name: "User",
             "metadata.example" => "001" }
    users = [user.merge(sourced_id: "02"), user.merge(sourced_id: "01", enabled_user: enabled)]
    bulk_archive({
                   file_users: table_csv(user_class, users, extensions: ["metadata.example"]),
                   file_demographics: table_csv(Meibo::Demographic, [{ sourced_id: "01", birth_date: "2012-01-02" }])
                 })
  end

  it "uses the profile's parser, initializer and set validation for buffer input" do
    roster = described_class.from_buffer(archive, profile: profile)
    user = roster.users.find("01")
    expect(roster.users).to be_an_instance_of(set_class)
    expect(roster.users.checked).to be(true)
    expect(user).to be_an_instance_of(user_class)
    expect(user.label).to eq("01/parsed@example.test")
    expect(user.extension_fields).to eq("metadata.example" => "001")
    expect(user.deconstruct_keys(nil)).to include(sourced_id: "01", enabled_user: true)
    expect(user.deconstruct).to eq(user.to_a)
    expect(CSV.parse_line(user.to_csv).first).to eq("01")
    expect(roster.demographics.first.birth_date).to eq(Date.new(2012, 1, 2))
  end

  it "preserves row order, line numbers, identity and the current roster across nested file reads" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "roster.zip")
      File.binwrite(path, archive.string)
      outer = described_class.from_file(path, profile: profile)
      Meibo.with_roster(outer) do
        user = outer.users.find("01")
        expect(outer.users.map(&:sourced_id)).to eq(%w[02 01])
        expect(user.lineno).to eq(3)
        expect(user.demographic.user).to equal(user)
        expect(outer.users.first.demographic).to be_nil
        expect do
          described_class.open(path, profile: profile) do |inner|
            expect(outer.demographics.first.user).to equal(inner.users.find("01"))
            raise "stop"
          end
        end.to raise_error(RuntimeError, "stop")
        expect(Meibo.current_roster).to equal(outer)
        expect(outer.demographics.first.user).to equal(user)
      end
    end
  end

  it "keeps the custom set for subsets and refreshes both indexes after appending" do
    users = described_class.from_buffer(archive, profile: profile).users
    expect(users.where(family_name: "Other")).to be_empty
    expect { users.find("03") }.to raise_error(Meibo::DataNotFoundError)

    new_user = user_class.new(sourced_id: "03", username: "new", given_name: "New", family_name: "Other")
    users << new_user
    subset = users.where(family_name: "Other")
    expect(subset).to be_an_instance_of(set_class)
    expect(subset.first).to equal(new_user)
    expect(users.find("03")).to equal(new_user)
  end

  it "can enumerate a reader's users after closing the ZIP" do
    users = nil
    Meibo::Reader.open_buffer(archive, profile: profile) { |reader| users = reader.each_user }
    expect(users).to be_an(Enumerator)
    expect(users.map(&:label)).to eq(%w[02/parsed@example.test 01/parsed@example.test])
  end

  it "raises a late CSV conversion error before yielding the first user" do
    seen = []
    expect do
      Meibo::Reader.open_buffer(archive(enabled: "bad"), profile: profile) do |reader|
        reader.each_user { |user| seen << user }
      end
    end.to raise_error(Meibo::InvalidDataTypeError) { |error| expect(error.field_info.line).to eq(3) }
    expect(seen).to be_empty
  end
end
