# The record a direct message is about: a lesson, a submission, a help
# request or a follow-up plan (L-1.8, L-2.5). Staff write from that record;
# the learner sees a link to their own view of it, and staff see a link to the
# staff view. Follow-up plans are staff records: only staff can attach one, and
# a learner reading the message never sees that it has a source.
#
# Only these types can be attached, only to a top-level message in a cohort's
# direct conversation, and only when the author can open the record and every
# learner in the conversation is the person the record belongs to. A learner
# can attach only a lesson the lesson page would open for them
# (LessonReadAccess); staff can attach any live lesson in the cohort's
# curriculum.
#
# The card is decided for each viewer when it is read or broadcast, never once
# for the sender. While schools are active the viewer's own school context
# decides it, by the same rule as the record's detail page (SourceRecordAccess):
# anyone that page wouldn't open for gets a neutral "Shared item unavailable"
# card with no title or link (a follow-up plan stays hidden instead).
class MessageSource
  # What `preload` (or `preload_recipients`) decided for one viewer; `json`
  # falls back to a fresh check for anything missing. While schools are active,
  # `context` is the viewer's school context, `cohorts` maps each cohort id
  # among the records being shown to whether that context can open it
  # (SourceRecordAccess.cohort_ids), and `features` are the school's feature
  # defaults when a help request needs them.
  Preloaded = Data.define(:viewer, :lesson_access, :context, :cohorts, :features)

  UNAVAILABLE_TITLE = "Shared item unavailable".freeze

  # API name => stored polymorphic type.
  TYPES = {
    "lesson" => "Lesson",
    "submission" => "Submission",
    "help_request" => "HelpRequest",
    "intervention" => "Intervention",
    "study_helper_thread" => "StudyHelperThread"
  }.freeze

  class << self
    def stored_type(api_type)
      TYPES[api_type.to_s]
    end

    def api_type(stored_type)
      TYPES.key(stored_type.to_s)
    end

    # Can `author` attach `source` to a message in `conversation`?
    def attachable?(source, author:, conversation:, context: SchoolContext.current)
      cohort = conversation&.cohort
      return false unless source && author && cohort

      if SchoolContext.enabled?
        return false unless context&.for_user?(author) && context.owns?(conversation) && context.owns?(cohort)

        staff_ids = SchoolRecipients.internal(
          school: context,
          users: conversation.users,
          roles: SchoolRecipients::STAFF_ROLES
        ).reorder(nil).pluck(:id)
        learners = conversation.users.reject { |member| staff_ids.include?(member.id) }
        return case source
               when Submission
          owner_id = source.user_id
          source.enrollment&.school_id == context.school_id &&
            source.enrollment&.cohort_id == cohort.id &&
            (author.id == owner_id || author.can_teach_cohort?(cohort, context: context)) &&
            learners.all? { |learner| learner.id == owner_id }
               when HelpRequest
          owner_id = source.student_id
          source.cohort&.school_id == context.school_id &&
            source.cohort_id == cohort.id &&
            (author.id == owner_id || author.can_teach_cohort?(cohort, context: context)) &&
            learners.all? { |learner| learner.id == owner_id }
               when Intervention
          owner_id = source.enrollment&.user_id
          source.enrollment&.school_id == context.school_id &&
            source.enrollment&.cohort_id == cohort.id &&
            context.staff? && author.can_teach_cohort?(cohort, context: context) &&
            learners.all? { |learner| learner.id == owner_id }
               when Lesson
          !source.archived? &&
            context.owns?(source) &&
            source.curriculum_module&.curriculum_id == cohort.curriculum_id &&
            author.can_access_cohort?(cohort, context: context) &&
            (context.staff? || LessonReadAccess.allowed?(author, source, cohort_id: cohort.id, context: context))
               when StudyHelperThread
          owner_id = source.user_id
          source.school_id == context.school_id &&
            source.cohort_id == cohort.id &&
            source.metadata_expires_at > Time.current &&
            ((author.id == owner_id && !context.observer? && source.learner_visible?) ||
              author.can_teach_cohort?(cohort, context: context)) &&
            learners.all? { |learner| learner.id == owner_id }
               else
          false
               end
      end

      learners = conversation.users.reject(&:staff?)
      case source
      when Submission
        owner_id = source.user_id
        source.enrollment&.cohort_id == cohort.id &&
          (author.id == owner_id || author.can_teach_cohort?(cohort)) &&
          learners.all? { |learner| learner.id == owner_id }
      when HelpRequest
        owner_id = source.student_id
        source.cohort_id == cohort.id &&
          (author.id == owner_id || author.can_teach_cohort?(cohort)) &&
          learners.all? { |learner| learner.id == owner_id }
      when Intervention
        owner_id = source.enrollment&.user_id
        source.enrollment&.cohort_id == cohort.id &&
          author.staff? && author.can_teach_cohort?(cohort) &&
          learners.all? { |learner| learner.id == owner_id }
      when Lesson
        !source.archived? &&
          source.curriculum_module&.curriculum_id == cohort.curriculum_id &&
          author.can_access_cohort?(cohort) &&
          (author.staff? || LessonReadAccess.allowed?(author, source, cohort_id: cohort.id))
      when StudyHelperThread
        owner_id = source.user_id
        source.cohort_id == cohort.id &&
          source.metadata_expires_at > Time.current &&
          ((author.id == owner_id && source.learner_visible?) ||
            author.can_teach_cohort?(cohort)) &&
          learners.all? { |learner| learner.id == owner_id }
      else
        false
      end
    end

    # Loads what `json` reads for a list of messages, so rendering a window of
    # sourced messages costs a fixed number of queries, and decides the
    # viewer's lesson access per conversation cohort in one batch. Pass the
    # result to `json` (through MessageJson.render) as `preloaded:`.
    def preload(messages, viewer:, context: SchoolContext.current)
      messages = messages.select(&:source_type)
      ActiveRecord::Associations::Preloader.new(records: messages, associations: :source).call
      sources = messages.filter_map(&:source)
      ActiveRecord::Associations::Preloader.new(records: sources.grep(Submission), associations: [ { content_block: :lesson }, :enrollment ]).call
      ActiveRecord::Associations::Preloader.new(records: sources.grep(HelpRequest), associations: :cohort).call if SchoolContext.enabled?
      # SourceRecordAccess.submission? reads the cohort (observers compare its curriculum).
      ActiveRecord::Associations::Preloader.new(records: sources.grep(Submission).filter_map(&:enrollment), associations: :cohort).call if SchoolContext.enabled?
      ActiveRecord::Associations::Preloader.new(records: sources.grep(Intervention), associations: { enrollment: [ :user, :cohort ] }).call
      threads = sources.grep(StudyHelperThread)
      ActiveRecord::Associations::Preloader.new(records: threads, associations: [ :cohort, { content_block: :lesson } ]).call if threads.any?
      ActiveRecord::Associations::Preloader.new(records: messages, associations: :direct_conversation).call

      lesson_access = {}
      if viewer && SchoolContext.enabled?
        # Every conversation cohort in one batch: a search page can span several.
        by_cohort = messages.select { |message| message.source.is_a?(Lesson) && context&.owns?(message.source) }
          .group_by { |message| message.direct_conversation&.cohort_id }.transform_values { |group| group.map(&:source) }
        unscoped = by_cohort.delete(nil)
        lesson_access.merge!(LessonReadAccess.check_cohorts(viewer, by_cohort, context: context).transform_values(&:allowed?)) if by_cohort.any?
        LessonReadAccess.check_many(viewer, unscoped, context: context).each { |lesson_id, result| lesson_access[[ lesson_id, nil ]] = result.allowed? } if unscoped
      elsif viewer
        lesson_messages = messages.select { |message| message.source.is_a?(Lesson) }
        lesson_messages.group_by { |message| message.direct_conversation&.cohort_id }.each do |cohort_id, group|
          LessonReadAccess.check_many(viewer, group.map(&:source), cohort_id: cohort_id, context: context).each do |lesson_id, result|
            lesson_access[[ lesson_id, cohort_id ]] = result.allowed?
          end
        end
      end
      return Preloaded.new(viewer: viewer, lesson_access: lesson_access, context: nil, cohorts: nil, features: nil) unless SchoolContext.enabled?

      viewer_context = context if viewer && context&.for_user?(viewer)
      cohort_ids = sources.filter_map { |source| record_cohort_id(source) }.uniq
      opened = viewer_context ? SourceRecordAccess.cohort_ids({ viewer.id => viewer_context }, cohort_ids).fetch(viewer.id, Set.new) : Set.new
      features = SourceRecordAccess.features(viewer_context) if viewer_context && sources.any?(HelpRequest)
      Preloaded.new(viewer: viewer, lesson_access: lesson_access, context: context,
        cohorts: cohort_ids.index_with { |cohort_id| opened.include?(cohort_id) }, features: features)
    end

    # `preload` for one message and everyone its broadcast reaches, each in
    # their own school context: `contexts` maps user id to the context of
    # their membership in the message's school (none: the card is unavailable
    # to them). The cost doesn't grow with the number of recipients. Returns
    # user id => Preloaded, to pass to `json` through MessageJson.render.
    def preload_recipients(message, recipients, contexts:, school: nil)
      return {} unless message.source_type

      preload([ message ], viewer: nil)
      source = message.source
      return {} unless source

      contexts = recipients.to_h { |user| [ user.id, contexts[user.id]&.then { |context| context if context.for_user?(user) } ] }
      record_cohort = record_cohort_id(source)
      opened = SourceRecordAccess.cohort_ids(contexts, [ record_cohort ])
      reader_context = contexts.each_value.find(&:itself)
      features = SourceRecordAccess.features(reader_context) if reader_context && source.is_a?(HelpRequest)
      cohort_id = message.direct_conversation&.cohort_id
      lesson_access = if source.is_a?(Lesson)
        LessonReadAccess.check_users(recipients, source, cohort_id: cohort_id, contexts: contexts, school: school).transform_values(&:allowed?)
      else
        {}
      end

      recipients.to_h do |user|
        access = lesson_access.key?(user.id) ? { [ source.id, cohort_id ] => lesson_access[user.id] } : {}
        decided = record_cohort ? { record_cohort => opened.fetch(user.id, Set.new).include?(record_cohort) } : {}
        [ user.id, Preloaded.new(viewer: user, lesson_access: access, context: contexts[user.id], cohorts: decided, features: features) ]
      end
    end

    # JSON for MessageJson, or nil when the record no longer exists. A lesson
    # the viewing learner can't open (not assigned or not released for them
    # yet) comes back as an untitled, unlinked lesson so the message never
    # reveals more than the lesson page would.
    def json(message, viewer: nil, preloaded: nil, context: SchoolContext.current)
      source = message.source
      unless source
        return unavailable(message) if message.source_type == "StudyHelperThread"

        return nil
      end
      return scoped_json(message, source, viewer: viewer, preloaded: preloaded, context: context) if SchoolContext.enabled?

      case source
      when Submission
        block = source.content_block
        lesson = block&.lesson
        cohort_id = source.enrollment&.cohort_id
        payload(message, title: lesson&.title || block&.title, lesson_id: lesson&.id, cohort_id: cohort_id,
          learner_path: lesson && lesson_path(lesson.id, cohort_id, block_id: block.id))
      when HelpRequest
        payload(message, title: source.context_label, lesson_id: nil, cohort_id: source.cohort_id,
          learner_path: internal_path(source.context_path))
      when Intervention
        # Staff only, and only staff who can open the plan: learners get no source at all.
        return nil unless viewer&.staff? && viewer.can_teach_cohort?(source.enrollment&.cohort)

        payload(message, title: source.enrollment.user.full_name, lesson_id: nil, cohort_id: source.enrollment.cohort_id, learner_path: nil)
      when Lesson
        lesson_json(message, source, viewer: viewer, preloaded: preloaded, context: context)
      when StudyHelperThread
        allowed = viewer && source.metadata_expires_at > Time.current &&
          (viewer.staff? ? viewer.can_teach_cohort?(source.cohort) : (source.user_id == viewer.id && source.learner_visible?))
        return unavailable(message) unless allowed

        study_helper_thread_payload(message, source)
      end
    end

    private

    # `json` while schools are active: decided in the viewer's own school
    # context, which must be for the viewer and the message's school.
    def scoped_json(message, source, viewer:, preloaded:, context:)
      return nil unless message.school_id

      preloaded = nil unless preloaded&.viewer == viewer
      context = preloaded.context if preloaded
      context = nil unless viewer && context&.for_user?(viewer) && context.school_id == message.school_id

      case source
      when Submission
        return unavailable(message) unless context &&
          SourceRecordAccess.submission?(source, user: viewer, context: context, cohorts: opened_cohorts(source, viewer, context, preloaded))

        block = source.content_block
        lesson = block&.lesson
        cohort_id = source.enrollment&.cohort_id
        payload(message, title: lesson&.title || block&.title, lesson_id: lesson&.id, cohort_id: cohort_id,
          learner_path: lesson && lesson_path(lesson.id, cohort_id, block_id: block.id))
      when HelpRequest
        return unavailable(message) unless context &&
          SourceRecordAccess.help_request?(source, user: viewer, context: context, cohorts: opened_cohorts(source, viewer, context, preloaded),
            features: context.staff? ? nil : preloaded&.features || SourceRecordAccess.features(context))

        payload(message, title: source.context_label, lesson_id: nil, cohort_id: source.cohort_id,
          learner_path: internal_path(source.context_path))
      when Intervention
        # Staff only, and only staff who can open the plan: learners get no source at all.
        return nil unless context &&
          SourceRecordAccess.intervention?(source, user: viewer, context: context, cohorts: opened_cohorts(source, viewer, context, preloaded))

        payload(message, title: source.enrollment.user.full_name, lesson_id: nil, cohort_id: source.enrollment.cohort_id, learner_path: nil)
      when Lesson
        return unavailable(message) unless context && source.school_id == context.school_id

        lesson_json(message, source, viewer: viewer, preloaded: preloaded, context: context)
      when StudyHelperThread
        return unavailable(message) unless context &&
          SourceRecordAccess.study_helper_thread?(source, user: viewer, context: context, cohorts: opened_cohorts(source, viewer, context, preloaded))

        study_helper_thread_payload(message, source)
      end
    end

    # A lesson the viewing learner can't open (not assigned or not released for
    # them yet) is an untitled, unlinked lesson.
    def lesson_json(message, source, viewer:, preloaded:, context:)
      cohort_id = message.direct_conversation&.cohort_id
      allowed = if preloaded&.viewer == viewer && preloaded.lesson_access.key?([ source.id, cohort_id ])
        preloaded.lesson_access[[ source.id, cohort_id ]]
      else
        viewer && LessonReadAccess.allowed?(viewer, source, cohort_id: cohort_id, context: context)
      end
      unless allowed
        return payload(message, title: "", lesson_id: nil, cohort_id: cohort_id, learner_path: nil).merge(id: nil)
      end

      payload(message, title: source.title, lesson_id: source.id, cohort_id: cohort_id,
        learner_path: lesson_path(source.id, cohort_id))
    end

    # The record's cohort ids the viewer's context can open, from the preload
    # when it decided them.
    def opened_cohorts(source, viewer, context, preloaded)
      cohort_id = record_cohort_id(source)
      return Set.new unless cohort_id
      return preloaded.cohorts[cohort_id] ? Set[cohort_id] : Set.new if preloaded&.cohorts&.key?(cohort_id)

      SourceRecordAccess.cohort_ids({ viewer.id => context }, [ cohort_id ]).fetch(viewer.id, Set.new)
    end

    def record_cohort_id(source)
      case source
      when Submission, Intervention then source.enrollment&.cohort_id
      when HelpRequest, StudyHelperThread then source.cohort_id
      end
    end

    def study_helper_thread_payload(message, source)
      block = source.content_block
      lesson = block&.lesson
      title = block&.title.presence || lesson&.title || "Hint helper conversation"
      payload(
        message,
        title: title,
        lesson_id: lesson&.id,
        cohort_id: source.cohort_id,
        learner_path: lesson && block ? lesson_path(lesson.id, source.cohort_id, block_id: block.id, thread_id: source.id) : nil
      )
    end

    def unavailable(message)
      payload(message, title: UNAVAILABLE_TITLE, lesson_id: nil, cohort_id: nil, learner_path: nil)
        .merge(id: nil, unavailable: true)
    end

    def payload(message, title:, lesson_id:, cohort_id:, learner_path:)
      {
        type: api_type(message.source_type),
        id: message.source_id,
        title: title.to_s,
        lesson_id: lesson_id,
        cohort_id: cohort_id,
        learner_path: learner_path
      }
    end

    def lesson_path(lesson_id, cohort_id, block_id: nil, thread_id: nil)
      path = "/lessons/#{lesson_id}"
      query = []
      query << "cohort_id=#{cohort_id}" if cohort_id
      query << "thread=#{thread_id}" if thread_id
      path += "?#{query.join('&')}" unless query.empty?
      path += "#block-#{block_id}" if block_id
      path
    end

    # Help request paths are built by the server from the request's context;
    # still, never hand the client anything but a same-site path.
    def internal_path(value)
      path = value.to_s
      return nil unless path.start_with?("/") && !path.start_with?("//") && !path.match?(/[\\\s]/)

      path
    end
  end
end
