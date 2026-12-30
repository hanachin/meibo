# meibo-duckdb

Optional adapter for comparing two large OneRoster Bulk ZIPs. It uses
DuckDB for CSV ingestion, validation and joins. Existing Meibo roster
reads do not load this adapter.

## Using the adapter from a checkout

Install the DuckDB 2.0.1 shared library and headers for your operating
system. The CI job in `.github/workflows/main.yml` shows the Linux x86-64
setup. For a custom location, make the library available to the dynamic
linker and set `BUNDLE_BUILD__DUCKDB` before installing the gems.

```sh
export BUNDLE_BUILD__DUCKDB="--with-duckdb-include=/path/to/include --with-duckdb-lib=/path/to/lib"
export LD_LIBRARY_PATH="/path/to/lib:$LD_LIBRARY_PATH"
export BUNDLE_GEMFILE=adapters/duckdb/Gemfile
bundle install
bundle exec rspec adapters/duckdb/spec
```

For an application, point both gems at the same checkout in the Gemfile.

```ruby
gem "meibo", path: "/path/to/meibo"
gem "meibo-duckdb", path: "/path/to/meibo/adapters/duckdb", require: "meibo/duckdb"
```

Use the same profile and `scope` as in the [comparison example](../../README.md#compare-two-bulk-zips).

```ruby
require "meibo/duckdb"

Meibo::Diff.compare(previous_zip, current_zip,
  profile: profile, scope: scope, backend: :duckdb,
  threads: 2, memory_limit_mib: 256
) do |diff|
  next if diff.on_hold?

  diff.each_change { |change| process(change) }
end
```

Each job creates a private temporary directory under the system temporary
directory. Plan space for the expanded CSV, normalized tables, spill data
and ordered results. These files may contain personal data. Use a protected
local volume and provision for concurrent jobs. Files are cleaned up when
the block exits, including on exceptions. A hard process kill can leave
files behind. DuckDB's memory limit does not cap the whole process.

The adapter reads the CSV columns as strings before applying conversions.
The comparison uses the source column positions for extensions, full outer
joins by string ID and null-safe value comparison. Change rows are copied
to disk and consumed incrementally to keep large result sets off the Ruby heap.
