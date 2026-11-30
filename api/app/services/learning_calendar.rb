class LearningCalendar
  TIMEZONE = Rails.application.config.x.school.boot_time_zone

  class << self
    def time_zone(school_id: nil)
      if SchoolContext.enabled? && school_id
        School.find(school_id).time_zone
      else
        Rails.application.config.x.school.time_zone
      end
    end

    def today(at: Time.current, school_id: nil)
      at.in_time_zone(time_zone(school_id: school_id)).to_date
    end
  end
end
