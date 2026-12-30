# Bulk ZIP comparison checks

Run from the repository root. Each command builds two temporary, synthetic
OneRoster ZIPs, verifies the output and removes the inputs. A failed check
raises an exception. No student records or external fixtures are needed.

```sh
bundle exec ruby benchmark/bulk_diff.rb small mix standard ruby
bundle exec ruby benchmark/bulk_diff.rb small mix standard roster

# After setting up the optional adapter
export BUNDLE_GEMFILE=adapters/duckdb/Gemfile
bundle exec ruby benchmark/bulk_diff.rb large mix standard duckdb
QUOTED=1 bundle exec ruby benchmark/bulk_diff.rb large mix standard duckdb
bundle exec ruby benchmark/bulk_diff.rb large full standard duckdb
BATCH_SIZE=127 bundle exec ruby benchmark/bulk_diff.rb large skew standard duckdb
DIFF_ONLY=1 bundle exec ruby benchmark/bulk_diff.rb large mix k12 duckdb
bundle exec ruby benchmark/bulk_diff.rb large unchanged v6 duckdb
```

See [adapter setup](../adapters/duckdb/README.md) for the native library.
The arguments are scale (`small` or `large`), scenario, profile (`standard`,
`k12`, `v6`) and backend. The in-memory Ruby comparison is limited to
`small` in this script. The independent `roster` baseline uses `mix standard`
only. It compares full model values by ID and resolves associations inside
each roster's own context. **Allow several GiB of memory** before running
`bundle exec ruby benchmark/bulk_diff.rb large mix standard roster`.

The default batch size is 1,000. Set `QUOTED=1` to quote every data field
and `DIFF_ONLY=1` to stop after verifying the change stream. To measure
concurrency, run two commands in separate processes and record resource
usage per process.

## Expected results

Each large ZIP has one academic session, 100 schools, 1,000 courses,
40,000 classes, 100,000 users, 100,000 roles and 1,000,000 enrollments.
The small fixture has 1,000 users and 10,000 enrollments. The current ZIP
always reverses the rows. The checks verify the expected IDs, operations
and changed headers in order, then check each selected relationship.

| Large scenario | Changes | Changed enrollments | Enrollments of changed users in current ZIP |
|---|---:|---:|---:|
| `mix` | 36,000 | 30,000 | 20,000 |
| `full` | 1,000,000 | 1,000,000 | 0 |
| `skew` | 1 | 0 | 1,000,000 |
| `unchanged` | 0 | 0 | 0 |

* `mix` replaces 1% of users, roles and enrollments and updates another
  1% in each table. Expect 12,000 additions, 12,000 updates and 12,000
  removal candidates. Added and removed enrollments have one side and
  updates have two, for 40,000 sets of user, school and class links.
* `full` changes every enrollment's `beginDate`.
* `skew` assigns every enrollment to one user, then changes only that
  user's name. The reverse traversal must split the children across batches.
* `unchanged` changes only row order.

## Example measurements

Linux x86-64, four CPU cores available to the container, 16 GiB memory,
Ruby 3.4.10, duckdb gem 2.0.1.0, DuckDB 2.0.1, two DuckDB threads and a
256 MiB DuckDB memory limit. Each run used a fresh process. The times
sum the printed phases, including ZIP reads, validation, comparisons,
iteration and checks. Fixture generation and final cleanup are excluded.
Linux `VmHWM` includes the whole process, including fixture generation.
Job disk is the sampled sum of file sizes in the comparison directory at
50 ms intervals. It excludes the original ZIPs and may miss short peaks.

| DuckDB workload | Seconds | Peak RSS (MiB) | Job disk (MiB) |
|---|---:|---:|---:|
| Standard mix, median of 3 | 6.80 | 291 | 87 |
| Standard mix, all data fields quoted | 7.99 | 306 | 106 |
| Standard mix, metadata only | 5.95 | 291 | 87 |
| Standard mix, two concurrent processes, per process | 7.59–7.77 | 289–290 | 87 |
| Standard mix, two concurrent processes, metadata only, per process | 5.86–5.88 | 288–290 | 87 |
| Standard full | 41.95 | 350 | 119 |
| Standard skew | 14.82 | 277 | 76 |
| Standard unchanged | 6.40 | 296 | 87 |
| Japan K-12 mix | 7.47 | 324 | 96 |
| Interoperability standard V6 mix | 8.15 | 323 | 96 |

The standard mix times were 6.45, 6.80 and 7.11 seconds. The full `roster`
run on the standard mix took 286.46 seconds and peaked at
3,675 MiB. It spent 272.36 seconds loading and validating both generations.
The change check agreed on all 36,000 keys, operations and field lists.
The roster run also verified 40,000 enrollment sides and 20,000 child rows.

The identifiers are short, most optional fields are empty and the standard
mix ZIPs total about 10.4 MiB compressed. Mixed quoting, escaped quotes and
embedded newlines trigger a streaming Ruby CSV structure check. Measure actual input
widths, quoting, cardinalities and concurrent jobs before setting limits.
The timings are examples from a shared machine. The database memory limit
does not bound process RSS.

## Query counts

In a separate standard mix run, we counted DuckDB connection queries and
summed the JSON profiler's `query.total_rows_scanned` with profiling coverage
set to `ALL`. Scans can vary with data layout and query plans.

| Phase | Queries for either scale | Rows scanned, small | Rows scanned, large |
|---|---:|---:|---:|
| Load, validate, match and compare seven tables | 85 | 177,754 | 17,578,110 |
| Read change metadata for seven tables | 7 | 360 | 36,000 |
| Preload user, school and class for both sides | 1 | 23,102 | 496,359 |
| Read current enrollments of changed users | 1 | 10,030 | 238,311 |

Batch sizes 1, 1,000 and 10,000 produced the same query and scan counts
within each scale. The [query-count spec](../adapters/duckdb/spec/meibo/diff/duck_db_backend_spec.rb)
also checks that reading a preloaded value runs zero SQL statements.
