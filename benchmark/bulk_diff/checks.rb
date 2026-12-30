# frozen_string_literal: true

module BulkDiff
  # Verify each emitted key, operation and header without buffering the result.
  class Checks
    ID_FORMAT = { enrollments: "e%07d", users: "u%06d", roles: "r%06d" }.freeze
    PRELOAD = { user: [:sourced_id], classroom: [:sourced_id], school: [:sourced_id] }.freeze

    def initialize(fixture, size)
      @counts = fixture.counts
      @scenario = fixture.scenario
      @size = size
    end

    def changes(diff)
      raise "Unexpected hold" if diff.on_hold?

      @counts.each do |table, count|
        stats = diff.summary.fetch(table)
        raise "Wrong snapshot sizes for #{table}" unless stats.before_count == count && stats.after_count == count
      end
      verify_rows(diff.each_change)
    end

    def verify_rows(changes)
      seen = Hash.new(0)
      changes.each do |change|
        verify_change(change, seen[change.table])
        seen[change.table] += 1
      end
      @counts.each_key do |table|
        raise "Wrong number of changes for #{table}" unless seen[table] == expected_count(table)
      end
      seen.values.sum
    end

    def preloaded(diff)
      count = 0
      diff.each_change_batch(table: :enrollments, size: @size, preload: PRELOAD) do |batch|
        raise "Batch overflow" unless batch.size.between?(1, @size)

        batch.each do |change|
          verify_change(change, count)
          verify_links(batch, change, :before, change.kind != :added)
          verify_links(batch, change, :after, change.kind != :removed_candidate)
          count += 1
        end
      end
      raise "Missing enrollment changes" unless count == expected_count(:enrollments)

      count
    end

    def reverse(diff)
      count = 0
      diff.each_related_batch(from: :users, relation: :enrollments, side: :after, size: @size) do |batch|
        raise "Batch overflow" unless batch.size.between?(1, @size)

        batch.each do |entry|
          verify_child(entry, count)
          count += 1
        end
      end
      expected = { "mix" => @counts[:enrollments] / 50, "skew" => @counts[:enrollments] }.fetch(@scenario, 0)
      raise "Wrong number of child rows" unless count == expected

      count
    end

    private

    def expected_count(table)
      return @counts.fetch(table) / 100 * 3 if @scenario == "mix" && ID_FORMAT.key?(table)
      return @counts.fetch(table) if @scenario == "full" && table == :enrollments
      return 1 if @scenario == "skew" && table == :users

      0
    end

    def verify_change(change, position)
      table = change.table
      expected = position
      kind = :updated
      if @scenario == "mix"
        count = @counts.fetch(table)
        group_size = count / 100
        kind = %i[removed_candidate updated added].fetch(position / group_size)
        expected = count + (position % group_size) if kind == :added
      end
      header = table == :users ? "givenName" : "beginDate"
      fields = kind == :updated ? [header] : []
      raise "Unexpected operation or columns" unless change.kind == kind && change.fields == fields
      raise "Wrong ID or order" unless change.id == format(ID_FORMAT.fetch(table), expected)
    end

    def verify_links(batch, change, side, present)
      person, school, classroom = link_ids(change.id.delete_prefix("e").to_i)
      user = batch.related(change, :user, side: side)
      klass = batch.related(change, :classroom, side: side)
      org = batch.related(change, :school, side: side)
      return if !present && [user, klass, org].all?(&:nil?)

      raise "Wrong user" unless present && user.fetch(:sourced_id) == format("u%06d", person)
      raise "Wrong class" unless klass.fetch(:sourced_id) == "class#{classroom}"
      raise "Wrong school" unless org.fetch(:sourced_id) == "org#{school}"
    end

    def link_ids(index)
      person = index / 10
      school = person % @counts[:organizations]
      slot = ((person / @counts[:organizations]) + (index % 10)) % 400
      [person, school, (slot * @counts[:organizations]) + school]
    end

    def verify_child(entry, position)
      expected = position
      if @scenario == "mix"
        chunk = @counts[:enrollments] / 100
        expected += position < chunk ? chunk : @counts[:enrollments] - chunk
      end
      parent = @scenario == "skew" ? 0 : expected / 10
      raise "Wrong parent" unless entry.parent_id == format("u%06d", parent)
      raise "Wrong child" unless entry.record.fetch(:sourced_id) == format("e%07d", expected)
    end
  end
end
