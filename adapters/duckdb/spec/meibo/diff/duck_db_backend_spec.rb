# frozen_string_literal: true

require "meibo/duckdb"
require_relative "../../../../../spec/support/diff_contract"

RSpec.describe Meibo::Diff::DuckDBBackend do
  include ComparisonArchives

  let(:backend) { :duckdb }

  it_behaves_like "a Bulk comparison backend"

  def count_queries(&)
    count = 0
    trace = TracePoint.new(:call) do |event|
      count += 1 if event.defined_class == DuckDB::Connection && event.method_id == :query
    end
    trace.enable(&)
    count
  end

  it "issues a single query per traversal and none during in-batch access" do
    rows = roster_rows
    rows[:file_enrollments] = 17.times.map { |i| rows[:file_enrollments].first.merge(sourced_id: "e#{i}") }
    old = files_for(rows)
    rows[:file_users].first[:given_name] = "Updated"
    rows[:file_enrollments].each { |row| row[:begin_date] = "2025-04-01" }
    compare(old, files_for(rows)) do |diff|
      preload = { user: [:given_name], classroom: [:title], school: [:name] }
      [1, 3, 100].each do |size|
        values = []
        total = count_queries do
          diff.each_change_batch(table: :enrollments, preload: preload, size: size) do |batch|
            reads = count_queries do
              batch.each do |change|
                values << batch.related(change, :user, side: :after).fetch(:given_name)
                batch.related(change, :classroom, side: :before)
                batch.related(change, :school, side: :after)
              end
            end
            expect(reads).to eq(0)
          end
        end
        expect(total).to eq(1)
        expect(values).to eq(Array.new(17, "Updated"))

        reverse = diff.each_related_batch(from: :users, relation: :enrollments, size: size, side: :after)
        expect(count_queries { expect(reverse.sum(&:size)).to eq(17) }).to eq(1)
      end
    end
  end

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
