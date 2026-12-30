# frozen_string_literal: true

require "meibo"
require "tmpdir"
require_relative "bulk_diff/fixture"
require_relative "bulk_diff/checks"
require_relative "bulk_diff/roster_baseline"

module BulkDiff
  PROFILES = {
    "standard" => Meibo::OneRoster::V1_2_1::PROFILE,
    "k12" => Meibo::JapanK12SchoolsProfile::V1::PROFILE,
    "v6" => Meibo::PSEInteroperabilityStandard::V6::PROFILE
  }.freeze

  class Run
    def initialize(scale, scenario = "mix", profile = "standard", backend = "ruby")
      users = { "small" => 1000, "large" => 100_000 }.fetch(scale)
      raise ArgumentError, "Use mix, full, skew or unchanged" unless %w[mix full skew unchanged].include?(scenario)
      raise ArgumentError, "Use ruby, duckdb or roster" unless %w[ruby duckdb roster].include?(backend)
      raise ArgumentError, "Use DuckDB for large inputs" if scale == "large" && backend == "ruby"
      raise ArgumentError, "The roster baseline uses mix standard" if backend == "roster" && [scenario, profile] != %w[mix standard]

      require "meibo/duckdb" if backend == "duckdb"
      @fixture = Fixture.new(users, PROFILES.fetch(profile), scenario)
      @checks = Checks.new(@fixture, Integer(ENV.fetch("BATCH_SIZE", "1000")))
      @backend = backend.to_sym
      puts "Ruby #{RUBY_VERSION} / #{backend} / #{profile} / #{users} users / #{scenario}"
    end

    def call
      Dir.mktmpdir("bulk-fixture-") do |dir|
        before = File.join(dir, "previous.zip")
        after = File.join(dir, "current.zip")
        @fixture.write(before, current: false)
        @fixture.write(after, current: true)
        puts "ZIP bytes: #{File.size(before) + File.size(after)}"
        GC.start
        measure(before, after)
      end
      puts File.read("/proc/self/status")[/^VmHWM:.+/] if File.exist?("/proc/self/status")
    end

    private

    def scope
      generation = { source: "synthetic", coverage: "district", complete: @fixture.counts.keys }
      { before: generation, after: generation, stable_ids: @fixture.counts.keys }
    end

    def measure(before, after)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return baseline(before, after, started) if @backend == :roster

      Meibo::Diff.compare(before, after, scope: scope, profile: @fixture.profile, backend: @backend) do |diff|
        started = report("Validated and compared", started)
        started = report("Verified changes", started, @checks.changes(diff))
        next if ENV["DIFF_ONLY"] == "1"

        started = report("Verified preloaded enrollments", started, @checks.preloaded(diff))
        report("Verified reverse lookup", started, @checks.reverse(diff))
      end
    end

    def baseline(before, after, started)
      pair = RosterBaseline.new(before, after, @fixture)
      started = report("Read both full rosters", started)
      changes = pair.changes
      started = report("Compared and verified changes", started, @checks.verify_rows(changes))
      return if ENV["DIFF_ONLY"] == "1"

      started = report("Verified enrollment sides", started, pair.verify_links(changes))
      report("Verified reverse lookup", started, pair.verify_children(changes))
    end

    def report(label, started, count = nil)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      puts "#{label}#{" (#{count})" if count} in #{(now - started).round(3)} s"
      now
    end
  end
end

BulkDiff::Run.new(ARGV.fetch(0, "small"), *ARGV.drop(1)).call
