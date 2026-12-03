module AttendanceRosterNames
  def self.for(enrollments, school_id:)
    active_ids = if school_id
      SchoolMembership.active.where(school_id: school_id, user_id: enrollments.map(&:user_id)).pluck(:user_id).to_set
    end

    enrollments.to_h do |enrollment|
      user = enrollment.user
      name = active_ids.nil? || active_ids.include?(user.id) ? user.full_name : user.email.split("@").first
      [ enrollment.id, name ]
    end
  end
end
