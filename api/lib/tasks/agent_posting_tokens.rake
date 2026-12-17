namespace :agent_posting do
  namespace :tokens do
    desc "Issue an assistant token for an accepted admin (prints the secret once)"
    task :create, [ :user_id, :name, :expires_in_days, :scopes ] => :environment do |_task, args|
      user = User.find(Integer(args.fetch(:user_id)))
      days = args[:expires_in_days].presence
      expires_at = days && Integer(days).days.from_now
      raw_scopes = args[:scopes].presence
      scopes = raw_scopes && raw_scopes.split(/[\s,]+/).reject(&:blank?)
      record, plaintext = AgentPostingToken.issue!(user: user, name: args.fetch(:name), expires_at: expires_at, scopes: scopes)
      warn "Created assistant token ID #{record.id} (#{record.name}, scopes: #{record.scopes.join(', ')}); save the following secret securely now."
      puts plaintext
    end

    desc "Revoke an assistant posting token by its record ID"
    task :revoke, [ :id ] => :environment do |_task, args|
      AgentPostingToken.find(Integer(args.fetch(:id))).revoke!
      puts "Revoked assistant posting token."
    end
  end
end
