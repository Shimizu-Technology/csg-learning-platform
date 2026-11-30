# frozen_string_literal: true

namespace :course_packages do
  desc "Convert a Markdown course repository into a schema-v1 course package JSON"
  task :convert_markdown, [ :source_dir, :output_json ] => :environment do |_task, args|
    source_dir = args[:source_dir].to_s.strip
    output_json = args[:output_json].to_s.strip
    dry_run = ENV["DRY_RUN"] == "1" || ENV["DRY_RUN"] == "true"
    compact = ENV["COMPACT"] == "1" || ENV["COMPACT"] == "true"

    if source_dir.empty?
      abort "Usage: bin/rails 'course_packages:convert_markdown[SOURCE_DIR,OUTPUT_JSON]'"
    end

    converter = CoursePackageMarkdownConverter.new(source_dir)
    package = converter.call
    json = converter.serialize(package, compact: compact)
    CoursePackageImporter.new(JSON.parse(json))
    summary = CoursePackageMarkdownConverter.summarize(package, json)

    if dry_run || output_json.empty?
      puts "Verified course package: #{summary[:key]} (revision #{summary[:revision]})"
      puts "  Modules: #{summary[:modules]}, Lessons: #{summary[:lessons]}, Blocks: #{summary[:blocks]}, Size: #{summary[:bytes]} bytes"
      puts json unless dry_run
    else
      CoursePackageMarkdownConverter.write_atomically(output_json, json)
      puts "Wrote #{output_json} (#{summary[:modules]} modules, #{summary[:lessons]} lessons, #{summary[:blocks]} blocks, #{summary[:bytes]} bytes)"
    end
  rescue CoursePackageMarkdownConverter::Error, CoursePackageImporter::InvalidPackage => error
    abort "Error: #{error.message}"
  end

  desc "Import a schema-v1 course package JSON into an explicit school (SCHOOL_SLUG=<slug>)"
  task :import, [ :package_json ] => :environment do |_task, args|
    package_path = args[:package_json].to_s.strip
    school_slug = ENV["SCHOOL_SLUG"].to_s.strip
    abort "Usage: SCHOOL_SLUG=<slug> bin/rails 'course_packages:import[PACKAGE_JSON]'" if package_path.empty? || school_slug.empty?

    if !SchoolContext.enabled? && school_slug != "csg"
      abort "Error: Non-CSG course package imports require multi-school activation (ACTIVE_SCHOOL_SLUGS). With the flag off, only SCHOOL_SLUG=csg is allowed."
    end

    school = SchoolContext.enabled? ? School.find_by!(slug: school_slug) : nil
    package = JSON.parse(File.read(package_path))
    result = CoursePackageImporter.new(package, school: school).call
    puts JSON.generate(result.merge(school_slug: school&.slug || school_slug))
  rescue ActiveRecord::RecordNotFound, Errno::ENOENT, JSON::ParserError, CoursePackageImporter::InvalidPackage => error
    abort "Error: #{error.message}"
  end
end
