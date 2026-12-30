# Meibo

Meibo is a ruby library for OneRoster CSV Binding Japan Profile.

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'meibo'
```

And then execute:

    $ bundle install

Or install it yourself as:

    $ gem install meibo

## Usage

```rb
# First, choose OneRoster profile
Meibo.default_profile = Meibo::Profiles["学習eポータル標準モデル Ver. 3.00"]

# Then open OneRoster file
Meibo::Roster.open("oneroster.zip") do |roster|
  roster.users.each do |user|
    import_user_to_your_system(user)
  end
end
```

### Reject duplicate userMasterIdentifier values

Duplicate `userMasterIdentifier` values are allowed by default. To restore the
validation used before version 0.29, create a profile with
`allow_duplicate_user_master_identifiers: false`:

```ruby
base_profile = Meibo::Profiles["学習eポータル標準モデル Ver. 3.00"]
profile = Meibo::Profile.new(
  builders: base_profile.builders,
  data_models: base_profile.data_models,
  data_set: base_profile.data_set,
  manifest_properties: base_profile.manifest_properties,
  allow_duplicate_user_master_identifiers: false
)

roster = Meibo::Roster.from_file("oneroster.zip", profile: profile)
```

This setting rejects duplicates across all users in a roster, regardless of
organization or role, with `Meibo::Error, "userMasterIdentifierが重複しています"`.
As before version 0.29, `nil` values are ignored by this duplicate check.
Other validation rules are unchanged.

The same setting applies to `Meibo::Roster.from_buffer` and
`roster.check_semantically_consistent`. To use the configured profile by default
in an application, set `Meibo.default_profile = profile` during initialization.
Profiles with `allow_duplicate_user_master_identifiers: true`, including the
built-in profiles, continue to allow duplicates.

### Compare two Bulk ZIPs

Use `Meibo::Diff.compare` to report changes without constructing roster models.
The default Ruby backend keeps both snapshots in memory and is intended for
small files. For large files use the [optional DuckDB adapter](adapters/duckdb/README.md).
Keep using `Roster.open` for custom models and their associations.

```ruby
profile = Meibo::Profiles["IMS OneRoster: CSV Binding Final Release v1.2.1"]
tables = %i[users organizations roles]
snapshot = { source: "example-sis", coverage: "district-a", complete: tables }
scope = { before: snapshot, after: snapshot, stable_ids: tables }

Meibo::Diff.compare("previous.zip", "current.zip", profile: profile, scope: scope) do |diff|
  diff.summary.each { |table, stats| report_counts(table, stats) }
  next if diff.on_hold?

  diff.each_change do |change|
    report_change(change.table, change.id, change.kind, change.fields)
  end
end
```

Give each snapshot its actual provider, coverage and complete tables. Only
include tables in `stable_ids` if the provider maintains their `sourcedId`
values across snapshots. Use the collection names in `Meibo::Roster::TABLES.values`.
The default holds tables with no shared IDs. To set provider-specific minimum
match rates in both directions, add e.g. `minimum_overlap: { users: 0.9 }` to
`scope`. An explicit zero permits a complete change of IDs for that table.

* The comparison supports the built-in OneRoster 1.2.1, Japan K-12 and Japanese
  interoperability standard V6 models. Choose the profile explicitly. The
  manifest version alone cannot distinguish all profiles.
* Both inputs are checked before the block runs. Invalid Bulk data, duplicate
  IDs, missing references, contradictory manifests, Delta and unsupported
  tables raise errors. A table absent from both inputs is omitted.
* The comparison rejects blank records, inconsistent row widths, invalid
  calendar dates and trailing text on dates. It compares timestamps as
  instants and preserves list order. Use explicit UTC offsets in the input
  for reproducible results. Empty fields and `NULL` are equivalent.
  Large numeric-looking IDs stay strings. Numeric fields such as
  `schoolYear` must fit a signed 128-bit integer.
* `summary` is keyed by table and includes `before_count`, `after_count`,
  `matched_count`, `before_match_rate`, `after_match_rate`, `added_count`,
  `updated_count`, `removed_candidate_count` and `hold_reason`. Unavailable
  counts are `nil`. A change in source, coverage or extension columns, an
  absent or incomplete table, or uncertain ID continuity holds that table.
  Held tables yield no changes. Other tables remain available for inspection.
* Inside the block, `each_change` accepts an optional `table:` filter. Changes
  are ordered by table and string ID. Updates (`:updated`) carry changed CSV
  headers in file order, including extensions. `:added` and `:removed_candidate`
  have empty field lists. No field values are included. Treat IDs as sensitive.
* A removal is a candidate for review. The library never deletes records,
  generates a Delta, or advances your baseline. Advance it only after a
  successful import.

### Read related rows in batches

Use `each_change_batch` inside the comparison block to select single related
records. The related record itself need not have changed. For example, when
an enrollment changes users, the old and new user IDs come from the
respective snapshots.

```ruby
diff.each_change_batch(
  table: :enrollments, size: 1_000,
  preload: { user: [:sourced_id], classroom: [:sourced_id], school: [:sourced_id] }
) do |batch|
  batch.each do |change|
    before = batch.related(change, :user, side: :before)
    after = batch.related(change, :user, side: :after)
    compare_links(change, before, after)
  end
end
```

`batch.related` performs no I/O. It returns a frozen hash of the requested
fields, or `nil` for a missing side or optional relationship. Asking for a
relation that was not requested raises `Meibo::Diff::NotPreloadedError`.
Choose scalar profile attribute names as symbols. Passwords, lists,
`date_last_modified` and arbitrary extensions are excluded. Only select
personal data you need. These hashes never use `Meibo.current_roster`.

A user's name change does not itself change an enrollment row. To find
enrollments of changed users, use `each_related_batch` separately for each
collection and side.

```ruby
diff.each_related_batch(
  from: :users, relation: :enrollments, side: :after,
  fields: %i[sourced_id class_sourced_id role], size: 1_000
) do |rows|
  rows.each { |row| process_enrollment(row.parent_id, row.record) }
end
```

Here `size` limits child rows. One parent can span multiple batches.
The default projection is `[:sourced_id]`. Reverse lookups are ordered by
parent and child ID. List references such as `agents` and `terms` retain
their original order and duplicates. Inspect `summary` first to distinguish
absent tables from empty results.

| Changed table | Single records for preload | Collections for each_related_batch |
|---|---|---|
| academic_sessions | parent | children |
| classes | school, course | enrollments, terms |
| courses | organization, school_year | classes |
| demographics | user | |
| enrollments | user, classroom, school | |
| organizations | parent | children, classes, courses, enrollments, roles |
| roles | user, organization, user_profile | |
| user_profiles | user | roles |
| users | primary_organization, demographic, home_classroom (Japanese profiles) | agents, enrollments, roles, user_profiles |

With DuckDB, each traversal uses one ordered export for the requested
relationships, independent of batch size. Iterate within `Diff.compare` and
release batches as you go. Repeating an entire traversal inside a loop will
repeat the export.

### Adopt comparisons alongside a model-based import

`Roster.open`, `Roster.from_file`, `Roster.from_buffer` and the reader APIs
continue to use the configured models and collections. Keep using them if
your code depends on custom parsing, validation, model methods or object
identity. The comparison API rejects custom models and collections.

First run comparisons alongside the existing import without changing the
baseline. Check counts, IDs, changed columns and any holds against your
provider's data. If your custom models use the same IDs and comparison
rules as a supported profile, you can narrow the work done by a user-row
import while keeping the current model objects.

```ruby
require "meibo/duckdb"

ids = Meibo::Diff.compare(previous_zip, current_zip,
  profile: comparison_profile, scope: scope, backend: :duckdb
) do |diff|
  next if diff.on_hold?

  diff.each_change(table: :users).filter_map do |change|
    change.id unless change.kind == :removed_candidate
  end
end

if ids && !ids.empty?
  Meibo::Roster.open(current_zip, profile: application_profile) do |roster|
    ids.each { |id| import_user(roster.users.find(id)) }
  end
end
```

This still loads one full roster and retains the selected IDs. If changes
to roles or enrollments should trigger imports too, handle those tables
separately. Resolve associations within each generation's own `Roster.open`
block. They use `Meibo.current_roster` at call time. To roll back, resume
the original full import from the last successful baseline.

See the [synthetic workload and measurements](benchmark/README.md) for
reproducible checks with 100,000 users and one million enrollments.

## Development

After checking out the repo, run `bin/setup` to install dependencies. Then, run `rake spec` to run the tests. You can also run `bin/console` for an interactive prompt that will allow you to experiment.

To install this gem onto your local machine, run `bundle exec rake install`. To release a new version, update the version number in `version.rb`, and then run `bundle exec rake release`, which will create a git tag for the version, push git commits and the created tag, and push the `.gem` file to [rubygems.org](https://rubygems.org).

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/hanachin/meibo. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [code of conduct](https://github.com/hanachin/meibo/blob/main/CODE_OF_CONDUCT.md).

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the Meibo project's codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/hanachin/meibo/blob/main/CODE_OF_CONDUCT.md).
