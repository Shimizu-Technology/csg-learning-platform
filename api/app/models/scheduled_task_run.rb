class ScheduledTaskRun < ApplicationRecord
  def self.task_key(name, school_id:)
    school_id ? "#{name}/school/#{school_id}" : name
  end
end
