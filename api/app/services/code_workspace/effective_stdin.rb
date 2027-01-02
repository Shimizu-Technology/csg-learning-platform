module CodeWorkspace
  # Stub — later Wave 1 tickets fill in effective stdin semantics.
  # Rule: a check's effective input is check.key?("stdin") ? check["stdin"] : (runner["stdin"] || "").
  module EffectiveStdin
    def self.for_check(runner:, check:)
      ""
    end
  end
end
