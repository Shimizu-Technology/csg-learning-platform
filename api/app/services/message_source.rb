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
class MessageSource
  # What `preload` decided for one viewer; `json` falls back to a fresh check
  # for anything missing.
  Preloaded = Data.define(:viewer, :lesson_access)

  # API name => stored polymorphic type.
  TYPES = {
    "lesson" => "Lesson",
    "submission" => "Submission",
    "help_request" => "HelpRequest",
    "intervention" => "Intervention"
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
      ActiveRecord::Associations::Preloader.new(records: sources.grep(Intervention), associations: { enrollment: [ :user, :cohort ] }).call
      ActiveRecord::Associations::Preloader.new(records: messages, associations: :direct_conversation).call

      lesson_access = {}
      if viewer
        lesson_messages = messages.select { |message| message.source.is_a?(Lesson) }
        lesson_messages.group_by { |message| message.direct_conversation&.cohort_id }.each do |cohort_id, group|
          lessons = if SchoolContext.enabled?
            group.map(&:source).select { |lesson| context&.owns?(lesson) }
          else
            group.map(&:source)
          end
          next if lessons.empty?

          LessonReadAccess.check_many(viewer, lessons, cohort_id: cohort_id, context: context).each do |lesson_id, result|
            lesson_access[[ lesson_id, cohort_id ]] = result.allowed?
          end
        end
      end
      Preloaded.new(viewer: viewer, lesson_access: lesson_access)
    end

    # JSON for MessageJson, or nil when the record no longer exists. A lesson
    # the viewing learner can't open (not assigned or not released for them
    # yet) comes back as an untitled, unlinked lesson so the message never
    # reveals more than the lesson page would.
    def json(message, viewer: nil, preloaded: nil, context: SchoolContext.current)
      source = message.source
      return nil unless source

      if SchoolContext.enabled?
        sid = SchoolRecipients.school_id_for(context) || message.school_id
        return nil unless sid && message.school_id == sid
      end

      case source
      when Submission
        return nil if SchoolContext.enabled? && source.enrollment&.school_id != sid

        block = source.content_block
        lesson = block&.lesson
        cohort_id = source.enrollment&.cohort_id
        payload(message, title: lesson&.title || block&.title, lesson_id: lesson&.id, cohort_id: cohort_id,
          learner_path: lesson && lesson_path(lesson.id, cohort_id, block_id: block.id))
      when HelpRequest
        return nil if SchoolContext.enabled? && source.cohort&.school_id != sid

        payload(message, title: source.context_label, lesson_id: nil, cohort_id: source.cohort_id,
          learner_path: internal_path(source.context_path))
      when Intervention
        # Staff only, and only staff who can open the plan: learners get no source at all.
        if SchoolContext.enabled?
          return nil unless source.enrollment&.school_id == sid
          return nil unless context&.for_user?(viewer) && context.staff? && viewer.can_teach_cohort?(source.enrollment&.cohort, context: context)
        else
          return nil unless viewer&.staff? && viewer.can_teach_cohort?(source.enrollment&.cohort)
        end

        payload(message, title: source.enrollment.user.full_name, lesson_id: nil, cohort_id: source.enrollment.cohort_id, learner_path: nil)
      when Lesson
        return nil if SchoolContext.enabled? && source.school_id != sid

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
    end

    private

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

    def lesson_path(lesson_id, cohort_id, block_id: nil)
      path = "/lessons/#{lesson_id}"
      path += "?cohort_id=#{cohort_id}" if cohort_id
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
