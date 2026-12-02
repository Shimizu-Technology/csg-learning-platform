# Which school_id values count as the same owner.
#
# Flag off (ACTIVE_SCHOOL_SLUGS empty), the app serves CSG only. The OK B
# stamp (schools:stamp_legacy_ownership) sets CSG's id on legacy rows, while
# flag-off writes keep leaving school_id NULL by design, so stamped and NULL
# rows mix. Both are CSG's: NULL and CSG are one legacy scope
# (LegacyCsgOwned::LEGACY_SCHOOL_IDS), and another school's id stays exact.
# Flag on, ownership is always the exact school_id.
#
# Reads only. Never use these to choose what a write stores.
module SchoolOwnership
  module_function

  # The school ids a filter should accept for this record or school id:
  # [nil, CSG] for a legacy-CSG owner with the flag off, otherwise [school_id].
  def legacy_ids_for(record_or_school_id)
    school_id = school_id_of(record_or_school_id)
    return [ school_id ] if SchoolContext.enabled?

    LegacyCsgOwned::LEGACY_SCHOOL_IDS.include?(school_id) ? LegacyCsgOwned::LEGACY_SCHOOL_IDS : [ school_id ]
  end

  # Whether two records or school ids have the same owner.
  def same_school?(left, right)
    legacy_ids_for(left).include?(school_id_of(right))
  end

  def school_id_of(record_or_school_id)
    case record_or_school_id
    when nil, Integer then record_or_school_id
    when School then record_or_school_id.id || raise(ArgumentError, "School has no id, so its school can't be determined")
    when ActiveRecord::Base then record_school_id(record_or_school_id)
    else record_or_school_id.school_id
    end
  end

  # Only a model without the column (the pre-deploy schema) is legacy CSG. A
  # row loaded without school_id is read again by id, never assumed unowned;
  # when it can't be read, this raises rather than guess.
  def record_school_id(record)
    return record[:school_id] if record.has_attribute?(:school_id)
    return nil unless record.class.column_names.include?("school_id")

    id = record.has_attribute?(:id) ? record.id : nil
    raise ArgumentError, "#{record.class.name} was loaded without school_id or id, so its school can't be determined" unless id

    rows = record.class.where(id: id).limit(1).pluck(:school_id)
    raise ArgumentError, "#{record.class.name} #{id} was loaded without school_id and no longer exists" if rows.empty?

    rows.first
  end
end
