# Rehearse the CSG cutover on the legacy synthetic data, before turning on the flag.
require_relative 'boot'
abort 'CSG activation fixtures require legacy mode' if SchoolContext.enabled?

owner = User.find_by!(id: 1, clerk_id: 'qa_admin', email: 'admin@example.invalid')
ENV['PLATFORM_OWNER_USER_ID'] = owner.id.to_s
ENV.delete('OWNER_ADMIN_EMAILS')

CsgSchoolBootstrap.new(apply: true).run
CsgMembershipBackfill.new(apply: true, confirm: CsgMembershipBackfill::CONFIRMATION).run
LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION).run
CsgReadinessConfiguration.new('APPLY' => '1', 'DRY_RUN' => '0',
  'CONFIRM' => CsgReadinessConfiguration::APPLY_CONFIRMATION).run
