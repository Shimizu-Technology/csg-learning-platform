# Shared media-reference and section-label validation for course packages.
# Kept free of Rails runtime dependencies so CoursePackageMarkdownConverter
# and scripts/course-package-convert stay standalone while sharing one rule set
# with CoursePackageImporter.
module CoursePackageMediaValidation
  MEDIA_BODY_URI_PATTERN = /(?:\b(?:https?|s3):\/\/|(?:(?:\A|[\s"'`(>=:,;\[{])\/\/(?:[^\s\/?#@"'`<>]*@)?(?:(?:[a-z0-9-]+(?:\.[a-z0-9-]+)+|localhost)(?::\d+)?(?:[\/?#]|\b)|\[[0-9a-f.]*:[0-9a-f.]*:[0-9a-f:.]*\](?::\d+)?(?:[\/?#]|\b|\z|[\s"'`)\]},;.:!?]))))/i
  MEDIA_BODY_S3_KEY_PATTERN = /(?:\A|[\s"'`(>=:,;\[{])\/?(?:content_videos|recordings|cohort_files|cohort_file_uploads|curriculum_files|curriculum_file_uploads|message_attachments|course_resource_uploads|uploads|videos)\/\S+/i

  module_function

  def media_reference?(text)
    return false unless text.is_a?(String) && !text.empty?

    MEDIA_BODY_URI_PATTERN.match?(text) || MEDIA_BODY_S3_KEY_PATTERN.match?(text)
  end

  def section_label_error(label, section_number:)
    return nil unless label.is_a?(String)

    if label.include?("\u0000")
      return "Recording section #{section_number} label cannot contain NUL characters"
    end

    if media_reference?(label)
      return "Media must be attached through the normal upload flow (recording section #{section_number} label cannot contain media URLs or storage keys)"
    end

    nil
  end
end
