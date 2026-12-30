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

## Development

After checking out the repo, run `bin/setup` to install dependencies. Then, run `rake spec` to run the tests. You can also run `bin/console` for an interactive prompt that will allow you to experiment.

To install this gem onto your local machine, run `bundle exec rake install`. To release a new version, update the version number in `version.rb`, and then run `bundle exec rake release`, which will create a git tag for the version, push git commits and the created tag, and push the `.gem` file to [rubygems.org](https://rubygems.org).

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/hanachin/meibo. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [code of conduct](https://github.com/hanachin/meibo/blob/main/CODE_OF_CONDUCT.md).

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the Meibo project's codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/hanachin/meibo/blob/main/CODE_OF_CONDUCT.md).
