# ./reseed-attendance.sh: put the filmed class back to untaken (Jonah at 2 absences, no attendance follow-up).
require_relative "guard"
repo = ENV.fetch("JAY_REPO")
require File.join(repo, "scripts/qa/boot")
require_relative "live_attendance"
cohort = Cohort.find_by!(name: "Spring Cohort")
JayLiveAttendance.reset(cohort: cohort)
setting = SchoolSetting.find_by!(school_id: cohort.school_id)
counts = AttendanceCounts.new(cohort, school_setting: setting).for_enrollments(cohort.enrollments.pluck(:id))
names = cohort.enrollments.joins(:user).pluck("enrollments.id", "users.first_name").to_h
puts counts.map { |id, c| "#{names[id]}: #{c[:absences]} absent, #{c[:attendance_sessions_taken]} taken" }.sort
