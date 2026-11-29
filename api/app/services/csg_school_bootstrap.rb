# Creates Code School of Guam as school 1 (Hafa Class wave 1). Run only through
# `bin/rails schools:bootstrap_csg`, never from a migration or seed, so the
# data step stays a separate, approved operation.
#
# Deterministic and repeat-safe: a dry run (the default) writes nothing; an
# applied run creates the row once and later runs report `already_present`.
# Any row that already claims ID 1 or the `csg` slug with a different identity,
# name or time zone is refused rather than overwritten. It never reads or
# writes users, roles or memberships.
class CsgSchoolBootstrap
  class Refused < StandardError
    attr_reader :reason

    def initialize(reason, message)
      @reason = reason
      super(message)
    end
  end

  PRODUCTION_CONFIRMATION = "csg-school-1".freeze
  REQUIRED_CONSTRAINT = "schools_csg_is_id_1".freeze
  LOCK_KEY = "hafa_class_csg_school_bootstrap".freeze
  SEQUENCE = "pg_get_serial_sequence('schools', 'id')::regclass".freeze

  def initialize(apply: false)
    @apply = apply
  end

  def run
    School.transaction do
      check_schema!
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
      advance_sequence! if @apply

      report(status)
    end
  end

  private

  def connection
    School.connection
  end

  def check_schema!
    return if connection.table_exists?(:schools) && connection.check_constraint_exists?(:schools, name: REQUIRED_CONSTRAINT)

    raise Refused.new("schema_not_ready", "schools table or #{REQUIRED_CONSTRAINT} is missing; run the reviewed migration first")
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

  # Generated IDs must start after the explicit ID 1. Never moves backwards, so
  # it is safe beside a concurrent insert that already drew a value.
  def advance_sequence!
    connection.select_value(<<~SQL)
      SELECT setval(#{SEQUENCE}, GREATEST(
        COALESCE((SELECT MAX(id) FROM schools), #{School::CSG_ID}),
        COALESCE(pg_sequence_last_value(#{SEQUENCE}), #{School::CSG_ID})
      ), true)
    SQL
  end

  # pg_sequence_last_value is NULL until the sequence first hands out a value.
  def next_generated_id
    connection.select_value("SELECT COALESCE(pg_sequence_last_value(#{SEQUENCE}) + 1, 1)")
  end

  def report(status)
    school = School.find_by(id: School::CSG_ID)
    {
      status: status,
      applied: @apply,
      school: school&.slice(:id, :name, :slug, :time_zone),
      expected: { id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE },
      next_generated_id: next_generated_id,
      schools_count: School.count,
      school_memberships_count: SchoolMembership.count
    }
  end
end
