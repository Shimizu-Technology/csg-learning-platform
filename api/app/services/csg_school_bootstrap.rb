# Creates Code School of Guam as school 1 (Hafa Class wave 1). Run only through
# `bundle exec rails schools:bootstrap_csg`, never from a migration or seed, so
# the data step stays a separate, approved operation.
#
# Deterministic and repeat-safe: a dry run (the default) writes nothing; an
# applied run inserts ID 1 explicitly once and later runs report
# `already_present`. It never touches the ID sequence, which the migration
# starts at 2. Any row that already claims ID 1 or the `csg` slug with a
# different identity, name or time zone is refused rather than overwritten. It
# reads and writes only `schools`: never users, roles or memberships.
class CsgSchoolBootstrap
  class Refused < StandardError
    attr_reader :reason

    def initialize(reason, message)
      @reason = reason
      super(message)
    end
  end

  CONFIRMATION = "csg-school-1".freeze
  REQUIRED_CONSTRAINT = "schools_csg_is_id_1".freeze
  LOCK_KEY = "hafa_class_csg_school_bootstrap".freeze
  # Catalog lookups only: to_regclass and pg_constraint never raise for a
  # missing table, so a partial schema cannot abort the surrounding transaction.
  READINESS = <<~SQL.freeze
    SELECT to_regclass('schools') IS NOT NULL AS schools,
      to_regclass('school_memberships') IS NOT NULL AS school_memberships,
      EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = '#{REQUIRED_CONSTRAINT}' AND contype = 'c' AND conrelid = to_regclass('schools')
      ) AS guard_constraint
  SQL

  def initialize(apply: false)
    @apply = apply
  end

  def run
    check_schema!
    School.transaction do
      connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{connection.quote(LOCK_KEY)}))") if @apply

      existing = School.find_by(id: School::CSG_ID)
      check_collisions!(existing)

      status =
        if existing
          "already_present"
        elsif @apply
          School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE)
          "created"
        else
          "would_create"
        end

      report(status)
    end
  end

  private

  def connection
    School.connection
  end

  def check_schema!
    readiness = connection.select_one(READINESS).transform_values { |value| ActiveModel::Type::Boolean.new.cast(value) }
    missing = readiness.reject { |_name, present| present }.keys
    return if missing.empty?

    raise Refused.new("schema_not_ready", "missing #{missing.join(', ')}; run the reviewed migration first")
  end

  def check_collisions!(existing)
    if existing && existing.slug != School::CSG_SLUG
      raise Refused.new("id_taken", "school #{School::CSG_ID} is #{existing.slug.inspect}, not #{School::CSG_SLUG}")
    end

    elsewhere = School.where(slug: School::CSG_SLUG).where.not(id: School::CSG_ID).pick(:id)
    raise Refused.new("slug_taken", "slug #{School::CSG_SLUG} belongs to school #{elsewhere}") if elsewhere

    return unless existing

    drift = { "name" => School::CSG_NAME, "time_zone" => School::CSG_TIME_ZONE }.filter_map do |attribute, expected|
      actual = existing.public_send(attribute)
      "#{attribute} is #{actual.inspect}, expected #{expected.inspect}" unless actual == expected
    end
    raise Refused.new("attribute_drift", drift.join("; ")) if drift.any?
  end

  # Reads the sequence without advancing it.
  def next_generated_id
    connection.select_value("SELECT CASE WHEN is_called THEN last_value + 1 ELSE last_value END FROM schools_id_seq")
  end

  def report(status)
    school = School.find_by(id: School::CSG_ID)
    {
      status: status,
      applied: @apply,
      school: school&.slice(:id, :name, :slug, :time_zone),
      expected: { id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE },
      next_generated_id: next_generated_id,
      schools_count: School.count
    }
  end
end
