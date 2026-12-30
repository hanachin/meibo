# frozen_string_literal: true

require_relative "../support/diff_contract"

RSpec.describe Meibo::Diff do
  include ComparisonArchives

  let(:backend) { :ruby }

  it_behaves_like "a Bulk comparison backend"

  it "does not fall back to an in-memory comparison when DuckDB has not been loaded" do
    hide_const("Meibo::Diff::DuckDBBackend")
    expect { compare({}, {}, backend: :duckdb, &:summary) }.to raise_error(Meibo::NotSupportedError, /meibo-duckdb/)
  end
end
