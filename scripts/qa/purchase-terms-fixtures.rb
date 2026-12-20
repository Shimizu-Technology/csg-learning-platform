# Local disposable QA fixtures for purchase terms acceptance (#847).
require_relative 'boot'
require_relative '../../api/test/support/offering_price_test_support'
extend OfferingPriceTestSupport

action = ARGV[0] || 'reset'

if action == 'reset'
  teacher = User.find(2)
  curriculum = Curriculum.find_by(name: 'QA Purchase Terms Curriculum')
  unless curriculum
    ActiveRecord::Base.transaction do
      curriculum = Curriculum.create!(name: 'QA Purchase Terms Curriculum', status: :active)
      mod = curriculum.modules.create!(name: 'Foundations', position: 0, day_offset: 0, schedule_days: 'weekdays')
      lesson = mod.lessons.create!(title: 'Getting started', position: 0, release_day: 0, lesson_type: :exercise, required: true)
      lesson.content_blocks.create!(title: 'Intro', position: 0, block_type: :text, body: 'Placeholder lesson text.')
    end
  end

  cohort = Cohort.find_by(name: 'QA Self-Paced Terms Course')
  unless cohort
    cohort = Cohort.create!(
      name: 'QA Self-Paced Terms Course',
      curriculum: curriculum,
      course_delivery: 'self_paced',
      cohort_type: :workshop,
      status: :active,
      start_date: LearningCalendar.today,
      public_title: 'Focused Programming Basics',
      public_description: 'Placeholder description for local browser QA.',
      public_image_url: nil,
      public_price_cents: 14_900,
      stripe_price_id: 'price_qa_purchase_terms',
      self_paced_access_months: 12,
      self_paced_support_weeks: 6,
      public_checkout_enabled: true,
      purchase_terms_text: "Placeholder terms v1.\n\nIncludes 12 months of lesson access and 6 weeks of instructor help.\nRefund rule: placeholder refund rule for QA.\nSales scope: placeholder region notice."
    )
    cohort.instructors << teacher
    cohort.update!(support_instructor: teacher)
  end

  cohort.update!(
    public_checkout_enabled: true,
    public_image_url: nil,
    unlisted: false,
    purchase_terms_text: "Placeholder terms v1.\n\nIncludes 12 months of lesson access and 6 weeks of instructor help.\nRefund rule: placeholder refund rule for QA.\nSales scope: placeholder region notice."
  )
  stamp_verified_offering_price(cohort)

  buyer = User.find_by(clerk_id: 'qa_terms_buyer')
  unless buyer
    buyer = User.create!(
      clerk_id: 'qa_terms_buyer',
      email: 'qa-terms-buyer@example.invalid',
      first_name: 'QA',
      last_name: 'Buyer',
      role: :student,
      community_terms_accepted_at: nil,
      community_terms_version: nil
    )
    ClerkIdentity.create!(user: buyer, issuer: 'https://test.clerk.invalid', clerk_user_id: buyer.clerk_id)
  end

  buyer.update!(community_terms_accepted_at: nil, community_terms_version: nil)
  CommunityPolicyAcceptance.where(user_id: buyer.id).delete_all
  CoursePurchase.where(user_id: buyer.id, cohort_id: cohort.id).delete_all
  Enrollment.where(user_id: buyer.id, cohort_id: cohort.id).delete_all

  puts JSON.generate(
    cohort_id: cohort.id,
    slug: cohort.public_slug,
    buyer_id: buyer.id,
    version: cohort.purchase_terms_version
  )
elsif action == 'update_terms_v2'
  cohort = Cohort.find_by!(name: 'QA Self-Paced Terms Course')
  cohort.update!(
    purchase_terms_text: "Placeholder terms v2 (updated).\n\nIncludes 12 months of lesson access and 6 weeks of instructor help.\nRefund rule: updated placeholder refund rule for QA.\nSales scope: placeholder region notice."
  )
  buyer = User.find_by!(clerk_id: 'qa_terms_buyer')
  purchase = CoursePurchase.find_by!(user_id: buyer.id, cohort_id: cohort.id)
  puts JSON.generate(
    cohort_id: cohort.id,
    purchase_id: purchase.id,
    version: cohort.purchase_terms_version,
    recorded_version: purchase.purchase_terms_acceptance&.dig('version')
  )
elsif action == 'expire_purchase'
  cohort = Cohort.find_by!(name: 'QA Self-Paced Terms Course')
  buyer = User.find_by!(clerk_id: 'qa_terms_buyer')
  purchase = CoursePurchase.find_by!(user_id: buyer.id, cohort_id: cohort.id)
  purchase.update!(status: 'expired', checkout_url: nil, checkout_expires_at: nil)
  puts JSON.generate(purchase_id: purchase.id, status: purchase.status)
elsif action == 'inspect_purchase'
  cohort = Cohort.find_by!(name: 'QA Self-Paced Terms Course')
  buyer = User.find_by!(clerk_id: 'qa_terms_buyer')
  purchase = CoursePurchase.find_by!(user_id: buyer.id, cohort_id: cohort.id)
  puts JSON.generate(
    purchase_id: purchase.id,
    status: purchase.status,
    acceptance: purchase.purchase_terms_acceptance
  )
else
  abort "Unknown action: #{action}"
end
