class RecordingPlay < ApplicationRecord
  def self.report(recording, id, student: nil)
    return false unless id.is_a?(String) && id.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

    insert({ school_id: recording.school_id, recording_id: recording.id, play_id: id,
      user_id: student&.id, public_link: student.nil?, created_at: Time.current },
      unique_by: [ :recording_id, :play_id ])
    true
  end

  def self.summary(recording, context, after)
    plays = where(school_id: context.school_id, recording_id: recording.id)
    # Keep new plays arriving during pagination out of this response's totals.
    plays = plays.where(id: ..(plays.maximum(:id) || 0))
    roster = recording.cohort.roster(context: context).with_read_access.select(:user_id)
    named = plays.where(user_id: roster)
    counts = named.where("user_id > ?", after).group(:user_id).order(:user_id).limit(26).count
    names = User.where(id: counts.keys).index_by(&:id)
    totals = plays.group(:public_link).count
    {
      total: totals.values.sum, anonymous: totals.fetch(true, 0),
      former: totals.fetch(false, 0) - named.count,
      students: counts.first(25).map { |id, count| { id: id, name: names.fetch(id).full_name, plays: count } },
      next_after: counts.size > 25 ? counts.keys[24] : nil,
      since: plays.minimum(:created_at)
    }
  end
end
