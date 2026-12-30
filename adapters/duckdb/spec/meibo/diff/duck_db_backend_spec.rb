# frozen_string_literal: true

require "meibo/duckdb"
require_relative "../../../../../spec/support/diff_contract"

RSpec.describe Meibo::Diff::DuckDBBackend do
  include ComparisonArchives

  let(:backend) { :duckdb }

  it_behaves_like "a Bulk comparison backend"

  it "rejects invalid resource limits" do
    expect { compare({}, {}, memory_limit_mib: 0, &:summary) }.to raise_error(ArgumentError)
    expect { compare({}, {}, threads: -1, &:summary) }.to raise_error(ArgumentError)
  end

  it "compares quoted extensions and fractional timestamps identically to Ruby" do
    key = "metadata.'quoted,field"
    previous = users(user("a\nb", date_last_modified: "2026-01-01T09:00:00.1234567+09:00", key => "a,b"),
                     user("02", grades: "P1, P2,"), extensions: [key])
    current = users(user("02", grades: "P1,P2"), user("a\nb", date_last_modified: "2026-01-01T00:00:00.1234568Z", key => "two\nlines"), extensions: [key])
    reference = compare(previous, current, backend: :ruby) { |diff| diff.each_change.to_a }
    actual = compare(previous, current) { |diff| diff.each_change.to_a }
    expect(actual).to eq(reference)
    expect(actual.first.fields).to eq(["dateLastModified", key])
  end

  it "keeps input values out of CSV parse errors" do
    raw = "#{Meibo::User.header_fields.to_csv}private-name,private-password\n"
    expect { compare({}, { file_users: raw }, &:summary) }.to raise_error(Meibo::Diff::InvalidInput) do |error|
      expect(error.message).not_to include("private-")
      expect(error.cause).to be_nil
    end
  end
end
