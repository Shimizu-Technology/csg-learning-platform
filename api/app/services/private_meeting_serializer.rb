class PrivateMeetingSerializer
  def self.slot(slot, booked_ids: [], class_zone: nil, viewer: nil)
    {
      id: slot.id,
      starts_at: slot.starts_at,
      ends_at: slot.ends_at,
      instructor_id: slot.instructor_id,
      instructor_name: slot.instructor.full_name,
      **instructor_zone(slot.instructor, class_zone: class_zone, viewer: viewer),
      available: slot.active? && !booked_ids.include?(slot.id)
    }
  end

  def self.booking(booking, staff: false, class_zone: nil, viewer: nil)
    data = {
      id: booking.id,
      cohort_id: booking.cohort_id,
      instructor_name: booking.instructor.full_name,
      **instructor_zone(booking.instructor, class_zone: class_zone, viewer: viewer),
      starts_at: booking.starts_at,
      ends_at: booking.ends_at,
      zoom_url: booking.zoom_url,
      status: booking.status,
      week_number: booking.week_number,
      reschedule_count: booking.student_change_count
    }
    if staff
      data[:student_name] = booking.student.full_name
      data[:student_id] = booking.student_id
    end
    data
  end

  def self.instructor_zone(instructor, class_zone:, viewer:)
    zone = instructor.time_zone
    if class_zone && zone && (zone != class_zone || SchoolTime.viewer_zone_override(viewer, school_zone: class_zone))
      { instructor_time_zone: zone }
    else
      {}
    end
  end
  private_class_method :instructor_zone
end
