require "digest"

module StudyHelper
  # The school teaching guide the helper sends, by version (foundation F6).
  # A published version's text never changes: an edit is a new version, and
  # the helper sends a new one only once VersionSet::TEACHING_GUIDE_VERSION
  # pins it, which closes the helper until a new gate record exists. The
  # foundation has no shared guide store yet; when one lands, these texts
  # move there under the same version strings.
  #
  # Version "1" was pinned before any guide text was sent, so it names none.
  #
  # Each text is a template filled from the deployment's brand configuration
  # (SchoolBrand.current). The version the helper pins (version_for) is the
  # template's key plus a digest of the filled-in text, so a brand change is
  # a new version set, never a silent change to a published guide.
  module TeachingGuide
    TEMPLATES = {
      "2" => <<~GUIDE
        %{school_name} teaching guide (Stage 1: tutor only)
        Students are beginners, often working alone late at night with nobody to ask. Leon teaches them. Help the way he would at his desk with one student: calm, plain words, one small step at a time.
        In a Stage 1 course, AI may explain an idea or an error, ask the student questions and give one hint at a time. It never writes or fixes the exercise code. Students who get answers handed to them practice well and then do worse once the help is gone, so the student does the thinking and the typing.
        Use only what the course has taught so far. If an idea hasn't been taught, don't bring it in. Give the one simplest path, with no options or extras.
        When there's an error, read it together: what the last line says, and which file and line it points to.
        Ask the student to explain their thinking back. Notice what they got right before what's wrong.
        Sound like a person talking: short sentences, no hype. Fine to say cool, solid, perfect, basically, let's go ahead. Never say awesome, great job, dive in or it's important to note.
      GUIDE
    }.freeze

    module_function

    # The guide sent for a template version, with the brand filled in.
    def text_for(version)
      template = TEMPLATES.fetch(version.to_s) { raise ArgumentError, "No study helper teaching guide for version #{version.inspect}" }
      format(template, school_name: SchoolBrand.current.name)
    end

    # The guide version the helper pins: the template version and the start
    # of the filled-in text's digest.
    def version_for(version)
      "#{version}.#{Digest::SHA256.hexdigest(text_for(version))[0, 12]}"
    end
  end
end
