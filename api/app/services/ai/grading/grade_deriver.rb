module Ai
  module Grading
    # Derives a recommended grade from verified rubric criterion ratings using
    # the active Curriculum#grading_scale rules.
    #
    # Unlike manual UI preview shortcuts, AI grading requires EVERY rubric
    # criterion to have a verified, supported rating before deriving ANY
    # recommended grade (including Redo). If any criterion lacks verified
    # support, returns status: "insufficient_evidence" with recommended_grade: nil.
    class GradeDeriver
      VALID_RATINGS = SubmissionCriterionResult.ratings.keys.freeze

      Result = Data.define(:status, :recommended_grade, :missing_criterion_ids, :complete) do
        def ready? = status == "ready"
        def insufficient_evidence? = status == "insufficient_evidence"
        def complete? = complete == true
      end

      class << self
        def call(grading_scale:, criteria:, verified_ratings_by_criterion_id:)
          new(
            grading_scale: grading_scale,
            criteria: criteria,
            verified_ratings_by_criterion_id: verified_ratings_by_criterion_id
          ).call
        end
      end

      def initialize(grading_scale:, criteria:, verified_ratings_by_criterion_id:)
        @grading_scale = grading_scale.to_s
        @criteria = Array(criteria)
        @verified_ratings_by_criterion_id = verified_ratings_by_criterion_id.is_a?(Hash) ? verified_ratings_by_criterion_id : {}
      end

      def call
        criterion_ids = @criteria.map { |c| c.respond_to?(:id) ? c.id : c.to_i }
        unless Curriculum::GRADING_SCALES.include?(@grading_scale) && criterion_ids.any?
          return insufficient(criterion_ids)
        end

        ratings = []
        missing = []

        criterion_ids.each do |criterion_id|
          rating = @verified_ratings_by_criterion_id[criterion_id] || @verified_ratings_by_criterion_id[criterion_id.to_s]
          rating_str = rating.to_s
          if VALID_RATINGS.include?(rating_str)
            ratings << rating_str
          else
            missing << criterion_id
          end
        end

        return insufficient(missing) if missing.any?

        grade = derive_grade(ratings)
        unless Curriculum.grades_for_scale(@grading_scale).include?(grade)
          return insufficient(criterion_ids)
        end

        Result.new(
          status: "ready",
          recommended_grade: grade,
          missing_criterion_ids: [],
          complete: true
        )
      end

      private

      def derive_grade(ratings)
        return "R" if ratings.include?("redo")
        return "P" if @grading_scale == "pass_redo"

        total = ratings.length
        exceeds_count = ratings.count("exceeds")
        developing_count = ratings.count("developing")

        if exceeds_count == total || (exceeds_count * 2 > total && developing_count.zero?)
          "A"
        elsif developing_count.positive?
          "C"
        else
          "B"
        end
      end

      def insufficient(missing_ids)
        Result.new(
          status: "insufficient_evidence",
          recommended_grade: nil,
          missing_criterion_ids: missing_ids,
          complete: false
        )
      end
    end
  end
end
