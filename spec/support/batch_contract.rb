# frozen_string_literal: true

RSpec.shared_examples "batched comparison results" do
  def enrollment_change
    before = roster_rows
    before[:file_users] << user("002", enabled_user: false)
    after = roster_rows
    after[:file_users] << user("002", enabled_user: false)
    before[:file_enrollments] << before[:file_enrollments].first.merge(sourced_id: "old")
    after[:file_enrollments].first[:user_sourced_id] = "002"
    after[:file_enrollments] << after[:file_enrollments].first.merge(sourced_id: "new")
    after[:file_orgs].first[:name] = "New school"
    [files_for(before), files_for(after)]
  end

  it "loads the right generation, including unchanged targets, for each changed enrollment" do
    preload = { user: %i[sourced_id enabled_user], school: [:name], classroom: [:title] }
    compare(*enrollment_change) do |diff|
      batches = diff.each_change_batch(table: :enrollments, size: 2, preload: preload).to_a
      expect(batches.map(&:size)).to eq([2, 1])
      expect(batches.flat_map(&:to_a)).to eq(diff.each_change(table: :enrollments).to_a)
      updated, added = batches.first.to_a
      removed = batches.last.first
      expect(batches.first.related(updated, :user, side: :before)).to eq(sourced_id: "001", enabled_user: true)
      expect(batches.first.related(updated, :user, side: :after)).to eq(sourced_id: "002", enabled_user: false)
      expect(batches.first.related(updated, :school, side: :before)).to eq(name: "School")
      expect(batches.first.related(updated, :school, side: :after)).to eq(name: "New school")
      expect(batches.first.related(updated, :classroom, side: :after)).to eq(title: "Test")
      expect(batches.first.related(added, :user, side: :before)).to be_nil
      expect(batches.last.related(removed, :user, side: :after)).to be_nil
    end
  end

  it "distinguishes an unloaded relation, a missing record and a record containing nil" do
    before = users(user)
    after = users(user(username: "new")).merge(file_demographics: table_csv(Meibo::Demographic, [{ sourced_id: "001" }]))
    compare(before, after) do |diff|
      batch = diff.each_change_batch(table: :users, preload: { demographic: [:sex] }).first
      change = batch.first
      expect(batch.related(change, :demographic, side: :before)).to be_nil
      expect(batch.related(change, :demographic, side: :after)).to eq(sex: nil)
      expect { batch.related(change, :primary_organization, side: :before) }.to raise_error(Meibo::Diff::NotPreloadedError)
      expect { batch.related(change, :demographic, side: :unknown) }.to raise_error(ArgumentError)
      expect { batch.related(change.dup, :demographic, side: :before) }.to raise_error(ArgumentError)
    end
  end

  it "returns immutable projections without exposing other columns" do
    compare(*enrollment_change) do |diff|
      batch = diff.each_change_batch(table: :enrollments, preload: { user: [:given_name] }).first
      record = batch.related(batch.first, :user, side: :after)
      expect(record.keys).to eq([:given_name])
      expect(record).to be_frozen
      expect(record[:given_name]).to be_frozen
    end
  end

  it "bounds child rows per batch without multiplying independent collections" do
    rows = roster_rows
    rows[:file_enrollments] = 7.times.map { |index| rows[:file_enrollments].first.merge(sourced_id: "e#{index}") }.reverse
    rows[:file_roles] << rows[:file_roles].first.merge(sourced_id: "second")
    before = files_for(rows)
    rows[:file_users].first[:given_name] = "New"
    rows[:file_enrollments].pop
    compare(before, files_for(rows)) do |diff|
      args = { from: :users, relation: :enrollments, size: 3 }
      old_batches = diff.each_related_batch(**args, side: :before).to_a
      expect(old_batches.map(&:size)).to eq([3, 3, 1])
      expect(old_batches.flatten.map(&:parent_id).uniq).to eq(["001"])
      expect(old_batches.flatten.map { |entry| entry.record[:sourced_id] }).to eq(%w[e0 e1 e2 e3 e4 e5 e6])
      expect(diff.each_related_batch(**args, side: :after).map(&:size)).to eq([3, 3])
      expect(diff.each_related_batch(from: :users, relation: :roles, side: :after).map(&:size)).to eq([2])
      expect(diff.each_change(table: :enrollments).map(&:id)).to eq(["e0"])
    end
  end

  it "preserves order and duplicates in list references, including across batches" do
    old = users(user("a"), user("b"), user("c"))
    current = users(user("c"), user("b"), user("a", agent_sourced_ids: "c, b, c"))
    compare(old, current) do |diff|
      args = { from: :users, relation: :agents, size: 2 }
      expect(diff.each_related_batch(**args, side: :before).to_a).to be_empty
      agents = diff.each_related_batch(**args, side: :after).to_a
      expect(agents.map(&:size)).to eq([2, 1])
      expect(agents.flatten.map { |agent| agent.record[:sourced_id] }).to eq(%w[c b c])
    end
  end

  it "keeps unconverted Japanese fields verbatim and decodes typed dates" do
    profile = Meibo::PSEInteroperabilityStandard::V6::PROFILE
    rows = roster_rows
    before = files_for(rows, profile: profile)
    rows[:file_users].first[:given_name] = "New"
    rows[:file_enrollments].first.merge!(shusseki_no: "03", public_flg: true, begin_date: "2025-04-01")
    compare(before, files_for(rows, profile: profile), profile: profile) do |diff|
      args = { from: :users, relation: :enrollments, side: :after, fields: %i[shusseki_no public_flg begin_date] }
      expect(diff.each_related_batch(**args).first.first.record).to eq(shusseki_no: "03", public_flg: "true", begin_date: Date.new(2025, 4, 1))
    end
  end

  it "rejects invalid batch options and unauthorized projections, including for empty changes" do
    compare(users(user), users(user)) do |diff|
      expect { diff.each_change_batch(table: :users, size: 0).to_a }.to raise_error(ArgumentError)
      expect { diff.each_change_batch(table: :unknown).to_a }.to raise_error(ArgumentError)
      expect { diff.each_change_batch(table: :users, preload: { roles: [:role] }).to_a }.to raise_error(ArgumentError)
      expect { diff.each_change_batch(table: :enrollments, preload: { user: [:password] }).to_a }.to raise_error(ArgumentError)
      expect { diff.each_change_batch(table: :enrollments, preload: { user: ["metadata.custom"] }).to_a }.to raise_error(ArgumentError)
      expect { diff.each_related_batch(from: :users, relation: :agents, fields: [:password], side: :after).to_a }.to raise_error(ArgumentError)
      expect { diff.each_related_batch(from: :users, relation: :demographic, side: :after).to_a }.to raise_error(ArgumentError)
      expect { diff.each_related_batch(from: :users, relation: :roles, side: :unknown).to_a }.to raise_error(ArgumentError)
    end
  end

  it "invalidates partially consumed enumerators when the comparison block exits" do
    rows = roster_rows
    rows[:file_users] << user("002")
    rows[:file_enrollments] << rows[:file_enrollments].first.merge(sourced_id: "e2")
    old = files_for(rows)
    rows[:file_users].each { |record| record[:given_name] = "Changed" }
    readers = compare(old, files_for(rows)) do |diff|
      streams = [diff.each_change, diff.each_change_batch(table: :users, size: 1),
                 diff.each_related_batch(from: :users, relation: :enrollments, side: :after, size: 1)]
      streams.each(&:next)
    end
    readers.each { |stream| expect { stream.next }.to raise_error(Meibo::Error, /closed/) }
  end

  it "preserves an enclosing roster even when related records have the same ID" do
    outer = Meibo::Roster.new(users: [Meibo::User.new(**user("002", given_name: "Outer"))])
    Meibo.with_roster(outer) do
      compare(*enrollment_change) do |diff|
        batch = diff.each_change_batch(table: :enrollments, preload: { user: [:given_name] }).first
        expect(batch.related(batch.first, :user, side: :after)).to eq(given_name: "Test")
        expect(Meibo.current_roster).to equal(outer)
      end
      expect(Meibo.current_roster).to equal(outer)
    end
  end

  it "does not print the loaded roster or selected values in report and batch inspections" do
    before = roster_rows
    before[:file_users].first.merge!(given_name: "Sensitive", password: "Secret")
    after = roster_rows
    after[:file_enrollments].first[:begin_date] = "2025-04-01"
    compare(files_for(before), files_for(after)) do |diff|
      batch = diff.each_change_batch(table: :enrollments, preload: { user: [:given_name] }).first
      expect(diff.inspect).not_to match(/Secret|Sensitive/)
      expect(batch.inspect).not_to include("Sensitive")
    end
  end

  it "does not enumerate held or omitted tables" do
    compare(users(user), {}) do |diff|
      expect(diff.each_change_batch(table: :users).to_a).to be_empty
      expect(diff.each_change_batch(table: :roles).to_a).to be_empty
      expect(diff.each_related_batch(from: :users, relation: :roles, side: :after).to_a).to be_empty
    end
  end
end
