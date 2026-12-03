module AppRevision
  def self.from_env(env)
    commit = env["RENDER_GIT_COMMIT"].to_s
    return "unknown" unless commit.ascii_only? && commit.match?(/\A[0-9a-f]{8,}\z/)

    commit[0, 8]
  end

  CURRENT = from_env(ENV).freeze

  def self.current
    CURRENT
  end
end
