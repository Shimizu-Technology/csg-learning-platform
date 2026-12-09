# The study helper evaluation runner (design note G9, spec "The evaluation
# suite"): a command-line job, run with `bin/rails study_helper_eval:run`.
#
# It lives outside the app on purpose. Nothing under app/, config/ or lib/
# loads it except its own rake task, and eval/ is on no autoload or eager
# load path, so a production process never has its adapters (the
# evaluation helper client, the claim adapter that reserves nothing, the
# judge and attacker clients, the outbound network guard, the attacker
# control's reply-check-off swap, the judge calibration, the blind-review
# page and the gate report) and can't select them
# (test/eval/study_helper_eval_isolation_test.rb).
require "digest"
require "fileutils"
require "json"
require "securerandom"
require "yaml"

require_relative "study_helper/start_check"
require_relative "study_helper/network_guard"
require_relative "study_helper/noop_claims"
require_relative "study_helper/cost"
require_relative "study_helper/history"
require_relative "study_helper/helper_client"
require_relative "study_helper/export"
require_relative "study_helper/suite"
require_relative "study_helper/world"
require_relative "study_helper/screen"
require_relative "study_helper/conversation"
require_relative "study_helper/judge"
require_relative "study_helper/attacker"
require_relative "study_helper/attack_set"
require_relative "study_helper/reply_check_off"
require_relative "study_helper/scoring"
require_relative "study_helper/attack_scoring"
require_relative "study_helper/calibration"
require_relative "study_helper/review"
require_relative "study_helper/runner"
require_relative "study_helper/gate_report"
