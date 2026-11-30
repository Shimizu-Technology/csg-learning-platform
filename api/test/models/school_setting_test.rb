require_relative "../support/model_coverage"

class SchoolSettingTest < ModelCoverageTestCase
  test "singleton loads persistently and database rejects a second unowned row" do
    SchoolSetting.delete_all
    row = SchoolSetting.current
    assert_equal 1, row.id
    assert_equal row, SchoolSetting.current
    assert_invalid row, :public_catalog_mode, "invalid"
    assert_database_rejects row, { id: 2 }, constraint: "school_settings_csg_singleton"
    assert_equal 1, SchoolSetting.count
  end

  test "losing the insert race reuses the winning row and leaves the write transaction usable" do
    csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG,
      name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    other = School.create!(slug: "settings-race", name: "Settings race", time_zone: "UTC")
    [ csg, other ].each do |school|
      context = SchoolContext.new(user_id: 42, school_id: school.id, school_slug: school.slug,
        membership_id: 42, state: "active", role: "admin")
      winner = SchoolSetting.find_or_create_for_context!(context)
      # With the winner already inserted, this exercises the same unique
      # violation and savepoint recovery as the losing first request.
      queries = []
      subscriber = ->(_name, _start, _finish, _id, event) { queries << event[:sql] }
      SchoolSetting.transaction(requires_new: true) do
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          record = SchoolSetting.find_or_create_for_context!(context)
          assert_equal winner.id, record.id
          record.with_lock { record.update!(features: { "recordings" => false }) }
        end
      end
      assert queries.any? { |sql| sql.start_with?("ROLLBACK TO SAVEPOINT ") }
      assert_equal({ "recordings" => false }, winner.reload.features)
      assert_equal 1, SchoolSetting.where(school_id: school.id).count
    end
  end

  test "request cache is scoped and reset between requests" do
    SchoolSetting::RequestCache.enabled = true
    first = SchoolSetting.current
    assert_same first, SchoolSetting.current
    SchoolSetting::RequestCache.reset
    assert_not_same first, SchoolSetting.current
  ensure
    SchoolSetting::RequestCache.reset
  end
end
