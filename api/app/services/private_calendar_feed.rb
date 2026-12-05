class PrivateCalendarFeed
  Event = Data.define(:uid, :starts_at, :ends_at, :changed_at, :title, :url)
  LIMIT = 1_000

  def initialize(access, at:)
    @context = access.context
    @at = at.utc
    @window = (@at - 30.days)..(@at + 366.days)
  end

  def events
    SchoolContext::Request.set(context: @context) do
      # Each entitlement snapshot must read the current by-school setting.
      setting = SchoolSetting.find_by(school_id: @context.school_id)
      @school_features = FeatureSwitches.for_setting(setting, school_id: @context.school_id, school_slug: @context.school_slug)
      @cohort_features = {}
      enum_for(:each_event).min_by(LIMIT) { |event| priority(event) }
    end
  end

  private

  def each_teaching_event(cohorts)
    cohort_ids = cohorts.filter_map { |cohort| cohort.id if features(cohort)["office_hours"] }
    sessions = @context.scope(OfficeHour).active.where(cohort_id: cohort_ids, starts_at: ..@window.end)
    sessions.where(recurrence: :weekly).or(sessions.where(ends_at: @window.begin..))
      .select(:id, :cohort_id, :active, :recurrence, :starts_at, :ends_at, :timezone, :title, :updated_at).find_each do |session|
      url = destination(schedule_path(session.cohort_id))
      session.each_occurrence_in(@window) do |ordinal, starts_at, ends_at|
        yield Event.new(uid: uid("session", session.id, ordinal), starts_at: starts_at, ends_at: ends_at,
          changed_at: session.updated_at, title: session.title, url: url)
      end
    end
  end

  def features(cohort)
    @cohort_features[cohort.id] ||= FeatureSwitches.for(cohort: cohort, school: @school_features)
  end

  def priority(event)
    if event.starts_at <= @at && event.ends_at && event.ends_at > @at
      [ 0, -event.starts_at.to_f, event.uid ]
    elsif event.starts_at >= @at
      [ 1, event.starts_at.to_f, event.uid ]
    else
      [ 2, -(event.ends_at || event.starts_at).to_f, event.uid ]
    end
  end

  def uid(kind, id, ordinal = nil)
    lineage = [ "calendar-#{kind}", @context.school_id, id, ordinal ].compact.join(":")
    digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, lineage)
    "#{digest}@learning-calendar"
  end

  def destination(path)
    FrontendUrlResolver.safe_deep_link(SchoolBranding.notification_path(path, @context.school_slug))
  end
end
