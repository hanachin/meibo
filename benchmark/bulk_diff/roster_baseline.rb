# frozen_string_literal: true

module BulkDiff
  # Independent comparison using only full model objects. The standard mix
  # fixture contains no extension columns or nonempty status values.
  class RosterBaseline
    def initialize(before, after, fixture)
      @before = Meibo::Roster.from_file(before, profile: fixture.profile)
      @after = Meibo::Roster.from_file(after, profile: fixture.profile)
      @counts = fixture.counts
    end

    def changes
      @counts.keys.sort.flat_map do |table|
        previous = @before.public_send(table)
        current = @after.public_send(table)
        rows = previous.filter_map { |row| compare_row(table, row, lookup(current, row.sourced_id)) }
        current.each do |row|
          rows << Meibo::Diff::Change.new(table, row.sourced_id, :added, []) unless lookup(previous, row.sourced_id)
        end
        rows.sort_by(&:id)
      end
    end

    def verify_links(changes)
      seen = 0
      [[@before, :added], [@after, :removed_candidate]].each do |roster, skip|
        Meibo.with_roster(roster) do
          changes.each do |change|
            next unless change.table == :enrollments && change.kind != skip

            verify_enrollment(roster.enrollments.find(change.id))
            seen += 1
          end
        end
      end
      raise "Missing enrollment sides" unless seen == @counts[:enrollments] * 4 / 100

      seen
    end

    def verify_children(changes)
      seen = 0
      Meibo.with_roster(@after) do
        changes.each do |change|
          next unless change.table == :users && change.kind != :removed_candidate

          @after.users.find(change.id).enrollments.each do |child|
            raise "Wrong parent" unless child.user_sourced_id == change.id

            seen += 1
          end
        end
      end
      raise "Missing child rows" unless seen == @counts[:enrollments] / 50

      seen
    end

    private

    def verify_enrollment(enrollment)
      raise "Wrong user" unless enrollment.user.sourced_id == enrollment.user_sourced_id
      raise "Wrong school" unless enrollment.school.sourced_id == enrollment.school_sourced_id
      raise "Wrong class" unless enrollment.classroom.sourced_id == enrollment.class_sourced_id
    end

    def lookup(collection, key)
      collection.find(key)
    rescue Meibo::DataNotFoundError
      nil
    end

    def compare_row(table, previous, current)
      return Meibo::Diff::Change.new(table, previous.sourced_id, :removed_candidate, []) unless current

      old = previous.to_a
      fresh = current.to_a
      return if old == fresh

      fields = current.class.header_fields.each_with_index.filter_map { |header, index| header if old[index] != fresh[index] }
      Meibo::Diff::Change.new(table, previous.sourced_id, :updated, fields)
    end
  end
end
