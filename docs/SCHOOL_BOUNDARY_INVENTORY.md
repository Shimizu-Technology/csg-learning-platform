# School boundary inventory

Wave 0-A baseline at `f15095a50323f66f3faa9506c377ff2df4e29fa7`. CSG Learn
serves Code School of Guam learners and staff. The paths below describe the
checkout before Actualize joins. The target is to make school explicit in
identity, course, operations and provider routing while preserving current CSG
behavior.

Sources are the Rails route set, controller callbacks and called policies, model
associations, the checked-in schemas, schedules, and web/mobile integration
code. The inventory describes source behavior and configuration defaults.
This PR changes the inventory and its CI check.

No route is school-isolated at this baseline, and admin bypass flows through
`User#can_access_cohort?`, `User#accessible_cohorts`, `StaffCohortScope#admin?`,
the admin branch of `LessonEditAccess`, and `Workspace.visible_for`.

| Manifest scope | Meaning at this baseline | Entries |
| --- | --- | ---: |
| `cohort_gated` | A record-level gate restricts the applicable instructors or learners through a cohort, enrollment, curriculum, workspace or record participation, with admin bypass where applicable. | 134 |
| `legacy_unscoped` | A route can reach shared school records, aggregate across unrestricted cohorts or workspaces, operate on cohort-less community records, or expose data to a shared recipient or stream. | 171 |
| `platform_global` | Account-owned identity, device or preference operation, or platform connection configuration. | 27 |
| `public` | No login required. Public offering and certificate data still need an explicit school selection contract. | 6 |
| `webhook` | Provider signature and event identity are the entry gates. Provider/account routing must resolve the school. | 2 |

The 340 manifest entries cover 338 controller actions plus Cable and the
GitHub Rack webhook, represented as `action_cable/connection#connect` and
`github_webhook_endpoint#call`. W5-MAIL adds `resend_mail_webhook_endpoint#call`, and W5-SIGNALS adds `school_sending#show` and `school_sending#release`. There are 381 non-internal Rails route rows
when method/path aliases are counted separately. Each manifest entry records
its method/path signatures and a `school_path` showing the primary ownership
path to check in Wave 2. It can be `cohort`, `enrollment`, `curriculum`,
`workspace` or `user`. For shared or platform actions, the field points to
the relevant record or actor for that review.

Use `legacy_unscoped` when any branch lists or searches across unrestricted
cohorts or workspaces for admins, targets a shared community workspace,
or reads or delivers data through a recipient pool or stream that includes
global admins. This includes actor-owned requests with shared side effects.
Keep `cohort_gated` for a record-specific gate with an admin override when
the action otherwise stays within the gated cohort, record or participants.
For example, a DM's existing participants still limit reading and delivery.
Public and webhook entries keep their entry-point classifications. Review
their shared data and side effects as part of Wave 2.

## Highest-risk shared records for Wave 2

1. Scope `User#can_access_cohort?` to the selected school before checking role or enrollment. [User](../api/app/models/user.rb#L311)
2. Scope `User#accessible_cohorts` to the selected school, including the admin branch used by listings. [User](../api/app/models/user.rb#L291)
3. Replace the global role test in `StaffCohortScope#admin?` with a selected-school grant. [StaffCohortScope](../api/app/services/staff_cohort_scope.rb#L24)
4. Constrain the admin branch of `LessonEditAccess` to the curriculum's school and its same-school sharing cohorts. [LessonEditAccess](../api/app/services/lesson_edit_access.rb#L80)
5. Scope `Workspace.visible_for` and the corresponding per-record visibility check, including community workspaces. [Workspace](../api/app/models/workspace.rb#L22)
6. **Global roles, Clerk account selection and bootstrap.** `require_admin!`
   tests the account role. Verified email can attach a provider identity to a
   global user, and owner-email rules can promote the user. Scope privileges
   through memberships after identity resolution. [ClerkAuthenticatable](../api/app/controllers/concerns/clerk_authenticatable.rb#L71)
7. **Cohort administration and learner rosters.** Admins see every cohort in
   `StaffCohortScope`. Admin-only cohort and enrollment mutations also address
   records by ID. Constrain admin paths as well as instructor assignments.
   [StaffCohortScope](../api/app/services/staff_cohort_scope.rb#L30) · [EnrollmentsController](../api/app/controllers/api/v1/enrollments_controller.rb#L175)
8. **Curriculum, modules, lessons and exercises.** Any staff member can browse
   the curriculum catalog and read lessons outside their assigned cohorts.
   Role-only block editor snapshots and exercise check-policy reads also reach
   shared material. Admins can change shared content for every consuming cohort.
   [CurriculaController](../api/app/controllers/api/v1/curricula_controller.rb#L11) · [LessonReadAccess](../api/app/services/lesson_read_access.rb#L91) · [LessonBlockEditorsController](../api/app/controllers/api/v1/lesson_block_editors_controller.rb#L22)
9. **Rubrics, objectives and feedback snippets.** Any staff member can read
   rubrics/objectives by curriculum ID. The shared snippet library lets staff
   create snippets and increment usage across cohorts. Edits and deletion
   require the creator or an admin. [RubricsController](../api/app/controllers/api/v1/rubrics_controller.rb#L15) · [LearningObjectivesController](../api/app/controllers/api/v1/learning_objectives_controller.rb#L15) · [FeedbackSnippetsController](../api/app/controllers/api/v1/feedback_snippets_controller.rb#L11)
10. **School policy, settings and announcement fan-out.** One settings row
   supplies defaults and any admin can update it. Staff and global announcements
   are visible across cohorts and fan-out selects a shared audience.
   [SchoolSetting](../api/app/models/school_setting.rb#L6) · [Announcement](../api/app/models/announcement.rb#L81)
11. **Community workspaces and messaging.** Community workspaces can lack a
   cohort, admins can see all active workspaces, and recipient scopes can
   include global admins. Scope `Workspace#available_users_scope` and
   `Channel#recipients` before directory reads, mentions, broadcasts and
   notification delivery. Bind `PresenceChannel::ADMIN_STREAM` to a school
   and recheck access on both publication and subscription.
   [Workspace](../api/app/models/workspace.rb#L140) · [Channel](../api/app/models/channel.rb#L100) · [Presence broadcast](../api/app/services/presence_broadcast_service.rb#L17)
12. **Moderation, account deletion and admin push.** Any admin can access the
   global safety queue; person-only reports have no cohort and staff can
   report users outside their workspace. Admin fan-out sends to the global
   admin population. [ContentReportsController](../api/app/controllers/api/v1/content_reports_controller.rb#L21) · [Staff bypass](../api/app/controllers/api/v1/content_reports_controller.rb#L136) · [NotificationDeliveryService](../api/app/services/notification_delivery_service.rb#L298)
13. **Presigned files and video.** Staff can stream a block video without the
   learner enrollment check. Upload and cleanup use shared S3 storage and
   optional cohort context. Authorize the school for both object access and
   deferred deletion. [ContentBlocksController](../api/app/controllers/api/v1/content_blocks_controller.rb#L339) · [UploadsController](../api/app/controllers/api/v1/uploads_controller.rb#L125)
14. **Catalog and payment fulfillment.** Public offering lookup selects from
   shared cohorts. One Stripe configuration and webhook route purchases by
   external identifiers and can update a learner's enrollment.
   [CourseOfferingsController](../api/app/controllers/api/v1/course_offerings_controller.rb#L21) · [CourseCheckoutWebhooksController](../api/app/controllers/api/v1/course_checkout_webhooks_controller.rb#L7)
15. **Scheduler, sender configuration and delivery context.** The tick uses
    a global lock, checkpoint names and one deployment time zone. Shared
    Resend sender, origin and brand can label or link notifications as the
    wrong school. [ScheduledTick](../api/app/services/scheduled_tick.rb#L64) · [SchoolBrand](../api/lib/school_brand.rb#L36)
16. **Alumni GitHub organization.** `Cohort::ALUMNI_GITHUB_ORGANIZATION`
    defaults alumni cohorts to `Code-School-of-Guam-Alumni`. Make the
    default school-specific and preserve it for CSG alumni cohorts.
    [Cohort constant](../api/app/models/cohort.rb#L12) · [Default assignment](../api/app/models/cohort.rb#L531)

## CI guard

The [Minitest check](../api/test/config/school_boundary_test.rb) is picked up by
the existing API `bin/rails test` commands in [CI](../.github/workflows/ci.yml).
It checks every booted action and its exact verb/path signatures, including
Rack endpoints and aliases. It rejects duplicate entries, unknown scopes or
ownership paths, blank policies, and new `legacy_unscoped` classifications
without a `reason`. The [frozen legacy baseline](../api/config/school_boundary_legacy_baseline.yml)
records the original exceptions. The CI `test` job prints any manifest diff
against the PR base in its job summary.

Prism scans each action, reachable local helpers (including `private def`),
and applicable named or inline `before_action`, `prepend_before_action`,
`append_before_action` and `around_action` callbacks, including symbol
conditions. It reads `ApplicationController` and statically included concerns
under `app/controllers/concerns`. It tracks `find`, `find_by`, `find_by!` and
`where` with `id` or `*_id` keys through any call chain rooted at a constant.
Calls to `params` or `*_params` and locals assigned from them count as
request-derived. Method parameters count too, including when their callers
pass records already checked for access.

Each action lists its call sites in `reviewed_lookups`. Each lookup requires a
`guard` note naming the existing check and any access it leaves open. Shared
Clerk checks reuse YAML aliases. Update the list when a matching call is added,
removed or changed in any scope. Review authorization order, dynamic callbacks,
service calls, and queries through relation variables separately.

## Route inventory

Keys use the Rails controller path and action. The API table omits the
`api/v1/` prefix from both the key and URL. PUT/PATCH aliases appear together.
Signed-in, student, staff and admin rows use Clerk authentication unless the
row specifies another credential. The policy column names the action-specific
gate. Staff includes instructor and admin. Where a cohort policy calls
`User#can_access_cohort?` or `StaffCohortScope`, admins currently bypass the
instructor assignment. That bypass must become school-aware.

| Action | Method and path | Auth | Current policy | Record reached | Scope |
| --- | --- | --- | --- | --- | --- |
| `activity_events#index` | `GET activity_events` | signed-in, staff for cohort feed, admin for school feed | `authorized_activity_scope` | ActivityEvent by user/cohort or all events for admin | `legacy_unscoped` |
| `agent/messages#create` | `POST agent/messages` | agent token | `authenticate_agent_token! + require_community_terms! + destination.can_post?` | Token owner and authorized channel or DM, with shared recipients for channel delivery | `legacy_unscoped` |
| `agent_posting_tokens#create` | `POST agent_posting_tokens` | admin | `require_admin! + current_user.agent_posting_tokens` | Own agent credentials | `platform_global` |
| `agent_posting_tokens#index` | `GET agent_posting_tokens` | admin | `require_admin! + current_user.agent_posting_tokens` | Own agent credentials | `platform_global` |
| `agent_posting_tokens#revoke` | `PATCH agent_posting_tokens/:id/revoke` | admin | `require_admin! + current_user.agent_posting_tokens` | Own agent credentials | `platform_global` |
| `announcements#create` | `POST announcements` | staff | `authorize_announcement_management! + can_manage? + Announcement#editable_by?` | Cohort announcements via taught cohort, global announcements via admin | `legacy_unscoped` |
| `announcements#destroy` | `DELETE announcements/:id` | staff | `authorize_announcement_management! + can_manage? + Announcement#editable_by?` | Cohort announcements via taught cohort, global announcements via admin | `legacy_unscoped` |
| `announcements#index` | `GET announcements` | signed-in | `base_announcements_scope / can_view? / can_manage_view?` | Published cohort or global announcements, admin management also sees drafts | `legacy_unscoped` |
| `announcements#show` | `GET announcements/:id` | signed-in | `base_announcements_scope / can_view? / can_manage_view?` | Published cohort or global announcements, admin management also sees drafts | `legacy_unscoped` |
| `announcements#update` | `PATCH/PUT announcements/:id` | staff | `authorize_announcement_management! + can_manage? + Announcement#editable_by?` | Cohort announcements via taught cohort, global announcements via admin | `legacy_unscoped` |
| `authoring_clones#create` | `POST cohorts/:id/clone`<br>`POST curricula/:id/clone`<br>`POST modules/:id/clone` | admin | `require_admin!` | Curriculum, module or cohort clone source and copy | `legacy_unscoped` |
| `cable_tokens#create` | `POST cable_token` | signed-in | `authenticate_user! + CableToken.issue` | Short-lived credential for current user | `platform_global` |
| `certificates#show` | `GET certificates/:code` | public | `Certificate::CODE_FORMAT + Certificate#verification_json` | Certificate by public code, then enrollment/cohort | `public` |
| `channels#create` | `POST channels` | staff | `require_staff! + workspace_for_mutation!` | Channel under manageable workspace or taught cohort | `legacy_unscoped` |
| `channels#destroy` | `DELETE channels/:id` | staff | `require_staff! + authorize_channel_teacher!` | Channel under manageable workspace | `legacy_unscoped` |
| `channels#index` | `GET channels` | signed-in | `Channel.visible_for + Workspace.visible_for` | Channels across visible workspaces, including all active workspaces for admin | `legacy_unscoped` |
| `channels#mark_read` | `PATCH channels/:id/read` | signed-in | `Channel#visible_to?` | Cohort or community workspace channel and caller read state | `legacy_unscoped` |
| `channels#show` | `GET channels/:id` | signed-in | `Channel#visible_to?` | Cohort or community workspace channel and caller read state | `legacy_unscoped` |
| `channels#update` | `PATCH/PUT channels/:id` | staff | `require_staff! + authorize_channel_teacher!` | Channel under manageable workspace | `legacy_unscoped` |
| `cohort_files#comments` | `GET cohorts/:cohort_id/files/:id/comments` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#complete` | `POST cohorts/:cohort_id/files/:id/complete` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#complete_version` | `POST cohorts/:cohort_id/files/:id/versions/:version_id/complete` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `legacy_unscoped` |
| `cohort_files#copy_from_cohort` | `POST cohorts/:cohort_id/files/copy_from_cohort` | staff | `authorize_cohort! + require_staff!` | Cohort Drive files; template import uses current curriculum, cohort copy also checks source | `cohort_gated` |
| `cohort_files#copy_to_students` | `POST cohorts/:cohort_id/files/:id/copy_to_students` | staff | `authorize_cohort! + require_staff!` | Cohort Drive files; template import uses current curriculum, cohort copy also checks source | `cohort_gated` |
| `cohort_files#create` | `POST cohorts/:cohort_id/files` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#create_comment` | `POST cohorts/:cohort_id/files/:id/comments` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `legacy_unscoped` |
| `cohort_files#create_version` | `POST cohorts/:cohort_id/files/:id/versions` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#destroy` | `DELETE cohorts/:cohort_id/files/:id` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#destroy_comment` | `DELETE cohorts/:cohort_id/files/:id/comments/:comment_id` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#doc` | `GET cohorts/:cohort_id/files/:id/doc` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#download` | `GET cohorts/:cohort_id/files/:id/download` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#export_zip` | `GET cohorts/:cohort_id/files/export_zip` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#import_curriculum` | `POST cohorts/:cohort_id/files/import_curriculum` | staff | `authorize_cohort! + require_staff!` | Cohort Drive files; template import uses current curriculum, cohort copy also checks source | `cohort_gated` |
| `cohort_files#index` | `GET cohorts/:cohort_id/files` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#preview` | `GET cohorts/:cohort_id/files/:id/preview` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#rename_folder` | `PATCH cohorts/:cohort_id/files/rename_folder` | staff | `authorize_cohort! + require_staff!` | Cohort Drive files; template import uses current curriculum, cohort copy also checks source | `cohort_gated` |
| `cohort_files#restore_revision` | `POST cohorts/:cohort_id/files/:id/revisions/:revision_id/restore` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#review` | `PATCH cohorts/:cohort_id/files/:id/review` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `legacy_unscoped` |
| `cohort_files#revision` | `GET cohorts/:cohort_id/files/:id/revisions/:revision_id` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#revisions` | `GET cohorts/:cohort_id/files/:id/revisions` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#update` | `PATCH/PUT cohorts/:cohort_id/files/:id` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#update_doc` | `PATCH cohorts/:cohort_id/files/:id/doc` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_files#versions` | `GET cohorts/:cohort_id/files/:id/versions` | signed-in, file-level checks | `authorize_cohort! + manageable_files / student_can_write?` | Cohort Drive files and their versions, revisions, comments and uploads; students restricted to shared or own files | `cohort_gated` |
| `cohort_grading#export_csv` | `GET cohorts/:cohort_id/grade_progress` | staff | `require_staff! + authorize_cohort_teacher!` + `grade_progress_csv` switch | Cohort learners' grades and progress as CSV | `cohort_gated` |
| `cohort_grading#index` | `GET cohorts/:cohort_id/modules/:module_id/submissions` | staff | `require_staff! + authorize_cohort_teacher!` | Cohort module, enrolled learners, submissions and GitHub sync | `cohort_gated` |
| `cohort_grading#sync_all` | `POST cohorts/:cohort_id/modules/:module_id/sync_github` | staff | `require_staff! + authorize_cohort_teacher!` | Cohort module, enrolled learners, submissions and GitHub sync | `cohort_gated` |
| `cohort_grading#sync_student` | `POST cohorts/:cohort_id/modules/:module_id/sync_github/:user_id` | staff | `require_staff! + authorize_cohort_teacher!` | Cohort module, enrolled learners, submissions and GitHub sync | `cohort_gated` |
| `cohort_instructor_assignments#create` | `POST cohorts/:cohort_id/instructor_assignments` | admin | `require_admin! + set_cohort` | Any cohort and its instructor assignments | `legacy_unscoped` |
| `cohort_instructor_assignments#destroy` | `DELETE cohorts/:cohort_id/instructor_assignments/:id` | admin | `require_admin! + set_cohort` | Any cohort and its instructor assignments | `legacy_unscoped` |
| `cohort_instructor_assignments#index` | `GET cohorts/:cohort_id/instructor_assignments` | admin | `require_admin! + set_cohort` | Any cohort and its instructor assignments | `legacy_unscoped` |
| `cohort_instructor_assignments#lesson_editing` | `PATCH cohorts/:cohort_id/instructor_assignments/:id/lesson_editing` | admin | `require_admin! + set_cohort` | Any cohort and its instructor assignments | `legacy_unscoped` |
| `cohort_learning_insights#show` | `GET cohorts/:cohort_id/learning_insights` | staff | `require_staff! + require_cohort_access!` | Cohort and enrolled learner metrics | `cohort_gated` |
| `cohort_module_submission_windows#update` | `PATCH cohorts/:cohort_id/modules/:module_id/submission_windows` | admin | `require_admin! + set_module` | Any cohort's curriculum module and submission window | `legacy_unscoped` |
| `cohort_release_communications#show` | `GET cohorts/:cohort_id/release_communications` | staff | `require_staff! + StaffCohortScope#visible?` | Cohort announcements, release delivery and scheduled sends | `cohort_gated` |
| `cohorts#accessible` | `GET cohorts/accessible` | staff for index, signed-in for accessible | `User#accessible_cohorts` | Cohorts by enrollment or assignment, all for admin | `legacy_unscoped` |
| `cohorts#announcements` | `PATCH cohorts/:id/announcements` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#class_resources` | `PATCH cohorts/:id/class_resources` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#create` | `POST cohorts` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#destroy` | `DELETE cohorts/:id` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#github_access` | `GET cohorts/:id/github_access` | staff | `require_staff! + authorize_staff_cohort!` | Cohort and its curriculum, resources or GitHub state | `cohort_gated` |
| `cohorts#github_sync_health` | `GET cohorts/:id/github_sync_health` | staff | `require_staff! + authorize_staff_cohort!` | Cohort and its curriculum, resources or GitHub state | `cohort_gated` |
| `cohorts#home` | `GET cohorts/:id/home` | signed-in | `User#can_access_cohort?` | Cohort home and caller enrollment | `cohort_gated` |
| `cohorts#index` | `GET cohorts` | staff for index, signed-in for accessible | `User#accessible_cohorts` | Cohorts by enrollment or assignment, all for admin | `legacy_unscoped` |
| `cohorts#module_access` | `PATCH cohorts/:id/module_access` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#setup_readiness` | `POST cohorts/:id/setup_readiness` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#show` | `GET cohorts/:id` | staff | `require_staff! + authorize_staff_cohort!` | Cohort and its curriculum, resources or GitHub state | `cohort_gated` |
| `cohorts#student_view` | `GET cohorts/:id/student_view` | staff | `require_staff! + authorize_staff_cohort!` | Cohort and its curriculum, resources or GitHub state | `cohort_gated` |
| `cohorts#update` | `PATCH/PUT cohorts/:id` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `cohorts#verify_offering_price` | `POST cohorts/:id/verify_offering_price` | admin | `require_admin!` | Any cohort, including enrollment and module settings, legacy resources, Stripe offering setup | `legacy_unscoped` |
| `community_policies#accept` | `POST community_policy/accept` | signed-in | `authenticate_user! + CommunityPolicy` | Shared school policy and user's acceptance | `legacy_unscoped` |
| `community_policies#show` | `GET community_policy` | signed-in | `authenticate_user! + CommunityPolicy` | Shared school policy and user's acceptance | `legacy_unscoped` |
| `content_blocks#create` | `POST lessons/:lesson_id/content_blocks` | staff | `require_staff! + LessonEditAuthorization#require_lesson_edit_access!` | Block through lesson/curriculum, including media key | `cohort_gated` |
| `content_blocks#destroy` | `DELETE content_blocks/:id` | staff | `require_staff! + LessonEditAuthorization#require_lesson_edit_access!` | Block through lesson/curriculum, including media key | `cohort_gated` |
| `content_blocks#generic_video_presign` | `POST video_presign` | staff | `require_lesson_media_upload_access!` | Shared S3 staging upload, optional cohort context | `legacy_unscoped` |
| `content_blocks#index` | `GET lessons/:lesson_id/content_blocks` | staff | `require_staff!` | Lesson or block by ID across curricula | `legacy_unscoped` |
| `content_blocks#show` | `GET content_blocks/:id` | staff | `require_staff!` | Lesson or block by ID across curricula | `legacy_unscoped` |
| `content_blocks#update` | `PATCH/PUT content_blocks/:id` | staff | `require_staff! + LessonEditAuthorization#require_lesson_edit_access!` | Block through lesson/curriculum, including media key | `cohort_gated` |
| `content_blocks#video_presign` | `POST content_blocks/:id/video_presign` | staff | `require_staff! + LessonEditAuthorization#require_lesson_edit_access!` | Block through lesson/curriculum, including media key | `cohort_gated` |
| `content_blocks#video_progress` | `PATCH content_blocks/:id/video_progress` | student | `require_student! + authorize_video_progress!` | Own enrollment and block video progress | `cohort_gated` |
| `content_blocks#video_stream` | `GET content_blocks/:id/video_stream` | signed-in | `authorize_video_access!` | Block media; students need curriculum enrollment/access, staff bypass | `legacy_unscoped` |
| `content_reports#create` | `POST content_reports` | signed-in | `shares_visible_workspace? + destination.visible_to?` | Own report, target person (workspace test bypassed for staff), optional visible message | `legacy_unscoped` |
| `content_reports#index` | `GET content_reports` | admin | `require_admin!` | School-wide report queue, reported people, messages and moderation | `legacy_unscoped` |
| `content_reports#show` | `GET content_reports/:id` | admin | `require_admin!` | School-wide report queue, reported people, messages and moderation | `legacy_unscoped` |
| `content_reports#update` | `PATCH/PUT content_reports/:id` | admin | `require_admin!` | School-wide report queue, reported people, messages and moderation | `legacy_unscoped` |
| `course_checkout_webhooks#create` | `POST course_checkout_webhooks` | Stripe signature | `Stripe::Webhook.construct_event` | Purchase by Stripe session or payment intent, fulfillment changes enrollment | `webhook` |
| `course_checkouts#create` | `POST course_checkouts` | student | `require_student! + require_community_terms! + CourseCheckout` | Any purchase-ready cohort in the shared public catalog. Fulfillment alerts every admin. | `legacy_unscoped` |
| `course_checkouts#index` | `GET course_checkouts` | student | `require_student! + current_user.course_purchases` | Own purchase, cohort and enrollment | `cohort_gated` |
| `course_checkouts#receipt` | `GET course_checkouts/:id/receipt` | student | `require_student! + current_user.course_purchases` | Own purchase, cohort and enrollment | `cohort_gated` |
| `course_checkouts#status` | `GET course_checkouts/:id/status` | student | `require_student! + current_user.course_purchases` | Own purchase, cohort and enrollment | `cohort_gated` |
| `course_offerings#index` | `GET course_offerings` | public | `offerings + Cohort#published_selected_content?` | Publicly enabled cohort and published course content | `public` |
| `course_offerings#show` | `GET course_offerings/:slug` | public | `offerings + Cohort#published_selected_content?` | Publicly enabled cohort and published course content | `public` |
| `course_outlines#show` | `GET course_outline` | signed-in | `User#can_access_cohort? + staff_enrollment / learner_enrollment` | Cohort and course outline through accessible context | `cohort_gated` |
| `course_packages#create` | `POST course_packages` | admin | `require_admin! + CoursePackageImporter` | Global package import into curriculum | `legacy_unscoped` |
| `course_packages#preview` | `POST course_packages/preview` | admin | `require_admin! + CoursePackageImporter` | Global package import into curriculum | `legacy_unscoped` |
| `curricula#create` | `POST curricula` | admin | `require_admin!` | Any curriculum template and dependent content | `legacy_unscoped` |
| `curricula#destroy` | `DELETE curricula/:id` | admin | `require_admin!` | Any curriculum template and dependent content | `legacy_unscoped` |
| `curricula#index` | `GET curricula` | staff | `require_staff!` | Shared curriculum catalog and course/module/lesson metadata | `legacy_unscoped` |
| `curricula#show` | `GET curricula/:id` | staff | `require_staff!` | Shared curriculum catalog and course/module/lesson metadata | `legacy_unscoped` |
| `curricula#update` | `PATCH/PUT curricula/:id` | admin | `require_admin!` | Any curriculum template and dependent content | `legacy_unscoped` |
| `curriculum_copies#create` | `POST cohorts/:cohort_id/curriculum_copy` | staff | `require_cohort_access! + CurriculumCopyForCohort` | Target cohort and curriculum copy | `cohort_gated` |
| `curriculum_copies#show` | `GET cohorts/:cohort_id/curriculum_copy` | staff | `require_cohort_access! + CurriculumCopyForCohort` | Target cohort and curriculum copy | `cohort_gated` |
| `curriculum_files#complete` | `POST curricula/:curricula_id/files/:id/complete` | admin | `require_admin! + authorize_curriculum! + require_editable_curriculum!` | Any editable curriculum's template files and storage | `legacy_unscoped` |
| `curriculum_files#create` | `POST curricula/:curricula_id/files` | admin | `require_admin! + authorize_curriculum! + require_editable_curriculum!` | Any editable curriculum's template files and storage | `legacy_unscoped` |
| `curriculum_files#create_doc` | `POST curricula/:curricula_id/files/docs` | admin | `require_admin! + authorize_curriculum! + require_editable_curriculum!` | Any editable curriculum's template files and storage | `legacy_unscoped` |
| `curriculum_files#create_link` | `POST curricula/:curricula_id/files/links` | admin | `require_admin! + authorize_curriculum! + require_editable_curriculum!` | Any editable curriculum's template files and storage | `legacy_unscoped` |
| `curriculum_files#destroy` | `DELETE curricula/:curricula_id/files/:id` | admin | `require_admin! + authorize_curriculum! + require_editable_curriculum!` | Any editable curriculum's template files and storage | `legacy_unscoped` |
| `curriculum_files#doc` | `GET curricula/:curricula_id/files/:id/doc` | staff via record policy | `authorize_curriculum!` | Template Drive file within course tied to a taught cohort or admin | `cohort_gated` |
| `curriculum_files#download` | `GET curricula/:curricula_id/files/:id/download` | staff via record policy | `authorize_curriculum!` | Template Drive file within course tied to a taught cohort or admin | `cohort_gated` |
| `curriculum_files#index` | `GET curricula/:curricula_id/files` | staff via record policy | `authorize_curriculum!` | Template Drive file within course tied to a taught cohort or admin | `cohort_gated` |
| `curriculum_files#preview` | `GET curricula/:curricula_id/files/:id/preview` | staff via record policy | `authorize_curriculum!` | Template Drive file within course tied to a taught cohort or admin | `cohort_gated` |
| `curriculum_files#update` | `PATCH/PUT curricula/:curricula_id/files/:id` | admin | `require_admin! + authorize_curriculum! + require_editable_curriculum!` | Any editable curriculum's template files and storage | `legacy_unscoped` |
| `curriculum_resources#complete` | `POST curricula/:curricula_id/resources/:id/complete` | admin | `require_admin! + authorize_curriculum!` | Any curriculum resource, subject to draft lock | `legacy_unscoped` |
| `curriculum_resources#create` | `POST curricula/:curricula_id/resources` | admin | `require_admin! + authorize_curriculum!` | Any curriculum resource, subject to draft lock | `legacy_unscoped` |
| `curriculum_resources#destroy` | `DELETE curricula/:curricula_id/resources/:id` | admin | `require_admin! + authorize_curriculum!` | Any curriculum resource, subject to draft lock | `legacy_unscoped` |
| `curriculum_resources#download` | `POST curricula/:curricula_id/resources/:id/download` | signed-in | `authorize_curriculum!` | Curriculum resource; taught cohort or read enrollment, per-resource read checks for students | `cohort_gated` |
| `curriculum_resources#index` | `GET curricula/:curricula_id/resources` | signed-in | `authorize_curriculum!` | Curriculum resource; taught cohort or read enrollment, per-resource read checks for students | `cohort_gated` |
| `dashboard#dismiss_start_here` | `PATCH dashboard/start_here` | signed-in | `authenticate_user! + current_user` | Own onboarding preference | `platform_global` |
| `dashboard#show` | `GET dashboard` | signed-in | `User#can_access_cohort? + accessible_cohorts / current_user.enrollments` | Learner or staff dashboard, admin can aggregate all cohorts; global announcements/settings | `legacy_unscoped` |
| `data_deletion_requests#create` | `POST data_deletion_requests` | signed-in | `authenticate_user! + current_user + AdminAlertJob` | Own request plus shared admin alerts | `legacy_unscoped` |
| `data_deletion_requests#index` | `GET data_deletion_requests` | admin | `require_admin!` | All account deletion requests | `legacy_unscoped` |
| `data_deletion_requests#show` | `GET data_deletion_requests/:id` | admin | `require_admin!` | All account deletion requests | `legacy_unscoped` |
| `data_deletion_requests#update` | `PATCH/PUT data_deletion_requests/:id` | admin | `require_admin!` | All account deletion requests | `legacy_unscoped` |
| `direct_conversations#available_users` | `GET direct_conversations/available_users` | signed-in | `Workspace#visible_to? + Workspace#messageable_users_for` | Visible workspace and eligible DM recipients, including global admins | `legacy_unscoped` |
| `direct_conversations#create` | `POST direct_conversations` | signed-in | `Workspace#visible_to? + Workspace#messageable_users_for` | Visible workspace and eligible DM recipients, including global admins | `legacy_unscoped` |
| `direct_conversations#index` | `GET direct_conversations` | signed-in | `DirectConversation.visible_for / DirectConversation#visible_to?` | Member-only DM, optional cohort filter and own read state | `cohort_gated` |
| `direct_conversations#mark_read` | `PATCH direct_conversations/:id/read` | signed-in | `DirectConversation.visible_for / DirectConversation#visible_to?` | Member-only DM, optional cohort filter and own read state | `cohort_gated` |
| `direct_conversations#show` | `GET direct_conversations/:id` | signed-in | `DirectConversation.visible_for / DirectConversation#visible_to?` | Member-only DM, optional cohort filter and own read state | `cohort_gated` |
| `editor_preferences#update` | `PATCH editor_preferences` | signed-in | `authenticate_user! + current_user` | Own editor preferences | `platform_global` |
| `enrollment_certificates#reissue` | `POST enrollments/:enrollment_id/certificate/reissue` | staff | `require_staff! + set_staff_enrollment` | Certificate in taught cohort | `cohort_gated` |
| `enrollment_certificates#revoke` | `POST enrollments/:enrollment_id/certificate/revoke` | staff | `require_staff! + set_staff_enrollment` | Certificate in taught cohort | `cohort_gated` |
| `enrollment_certificates#show` | `GET enrollments/:enrollment_id/certificate` | signed-in owner | `set_owned_enrollment` | Own enrollment and certificate | `cohort_gated` |
| `enrollment_certificates#update` | `PATCH/PUT enrollments/:enrollment_id/certificate` | signed-in owner | `set_owned_enrollment` | Own enrollment and certificate | `cohort_gated` |
| `enrollment_restarts#create` | `POST enrollments/:enrollment_id/restart` | admin | `require_admin! + EnrollmentRestartService` | Any enrollment and related learner state | `legacy_unscoped` |
| `enrollments#bulk` | `POST cohorts/:cohort_id/enrollments/bulk` | admin | `require_admin!` | Any cohort roster or enrollment by ID | `legacy_unscoped` |
| `enrollments#create` | `POST cohorts/:cohort_id/enrollments` | admin | `require_admin!` | Any cohort roster or enrollment by ID | `legacy_unscoped` |
| `enrollments#destroy` | `DELETE enrollments/:id` | admin | `require_admin!` | Any cohort roster or enrollment by ID | `legacy_unscoped` |
| `enrollments#index` | `GET cohorts/:cohort_id/enrollments` | admin | `require_admin!` | Any cohort roster or enrollment by ID | `legacy_unscoped` |
| `enrollments#show` | `GET enrollments/:id` | admin | `require_admin!` | Any cohort roster or enrollment by ID | `legacy_unscoped` |
| `enrollments#update` | `PATCH/PUT enrollments/:id` | admin | `require_admin!` | Any cohort roster or enrollment by ID | `legacy_unscoped` |
| `exercise_check_policies#destroy` | `DELETE content_blocks/:content_block_id/check_policy` | staff | `require_staff! + LessonEditAuthorization#require_lesson_edit_access!` | Check policy through block, lesson and curriculum | `cohort_gated` |
| `exercise_check_policies#show` | `GET content_blocks/:content_block_id/check_policy` | staff | `require_staff!` | Any exercise block and its check policy | `legacy_unscoped` |
| `exercise_check_policies#update` | `PATCH/PUT content_blocks/:content_block_id/check_policy` | staff | `require_staff! + LessonEditAuthorization#require_lesson_edit_access!` | Check policy through block, lesson and curriculum | `cohort_gated` |
| `feature_settings#changes` | `GET cohorts/:cohort_id/feature_settings/changes`<br>`GET feature_settings/changes` | admin | `require_admin!` | Singleton SchoolSetting, arbitrary cohort overrides and FeatureSwitchChange audit | `legacy_unscoped` |
| `feature_settings#show` | `GET cohorts/:cohort_id/feature_settings`<br>`GET feature_settings` | admin | `require_admin!` | Singleton SchoolSetting, arbitrary cohort overrides and FeatureSwitchChange audit | `legacy_unscoped` |
| `feature_settings#update` | `PATCH cohorts/:cohort_id/feature_settings`<br>`PATCH/PUT feature_settings` | admin | `require_admin!` | Singleton SchoolSetting, arbitrary cohort overrides and FeatureSwitchChange audit | `legacy_unscoped` |
| `feedback_snippets#create` | `POST feedback_snippets` | staff | `require_staff! + set_active_snippet for use` | Shared snippet library and use counter | `legacy_unscoped` |
| `feedback_snippets#destroy` | `DELETE feedback_snippets/:id` | staff owner or admin | `require_staff! + require_owner_or_admin!` | Shared snippet; creator or any admin can change it | `legacy_unscoped` |
| `feedback_snippets#index` | `GET feedback_snippets` | staff | `require_staff! + set_active_snippet for use` | Shared snippet library and use counter | `legacy_unscoped` |
| `feedback_snippets#update` | `PATCH/PUT feedback_snippets/:id` | staff owner or admin | `require_staff! + require_owner_or_admin!` | Shared snippet; creator or any admin can change it | `legacy_unscoped` |
| `feedback_snippets#use` | `POST feedback_snippets/:id/use` | staff | `require_staff! + set_active_snippet for use` | Shared snippet library and use counter | `legacy_unscoped` |
| `github_app_installations#callback` | `POST github_app/setup` | admin | `set_admin_cohort! + GithubAppSetup.context for create/callback` | Any GitHub-enabled cohort; installation and actor-bound state | `legacy_unscoped` |
| `github_app_installations#create` | `POST cohorts/:cohort_id/github_app_installations` | admin | `set_admin_cohort! + GithubAppSetup.context for create/callback` | Any GitHub-enabled cohort; installation and actor-bound state | `legacy_unscoped` |
| `github_app_installations#index` | `GET cohorts/:cohort_id/github_app_installations` | admin | `set_admin_cohort! + GithubAppSetup.context for create/callback` | Any GitHub-enabled cohort; installation and actor-bound state | `legacy_unscoped` |
| `github_app_installations#prepare` | `POST cohorts/:cohort_id/github_app_installations/prepare` | admin | `set_admin_cohort! + GithubAppSetup.context for create/callback` | Any GitHub-enabled cohort; installation and actor-bound state | `legacy_unscoped` |
| `github_identities#callback` | `POST github_identity/callback` | signed-in enrollment owner | `GithubIdentityAuthorization.connect` | Own GitHub identity, signed state bound to actor/enrollment | `cohort_gated` |
| `github_identities#prepare` | `POST enrollments/:enrollment_id/github_identity/prepare` | signed-in enrollment owner | `current_user.enrollments + GithubIdentityAuthorization.prepare` | Own enrollment and GitHub OAuth state | `cohort_gated` |
| `github_repository_bindings#create` | `POST enrollments/:enrollment_id/github_repository_bindings` | student owner or admin | `set_enrollment! + available_installations` | Active enrollment's repository bindings, module and allowed installation | `cohort_gated` |
| `github_repository_bindings#index` | `GET enrollments/:enrollment_id/github_repository_bindings` | student owner or admin | `set_enrollment! + available_installations` | Active enrollment's repository bindings, module and allowed installation | `cohort_gated` |
| `github_repository_bindings#verify` | `POST enrollments/:enrollment_id/github_repository_bindings/:id/verify` | student owner or admin | `set_enrollment! + available_installations` | Active enrollment's repository bindings, module and allowed installation | `cohort_gated` |
| `grading_queue#index` | `GET grading_queue` | staff | `require_staff! + require_cohort_access! + GradingQueue` | Queue over selected/taught cohorts or all for admin; pending work and follow-ups | `legacy_unscoped` |
| `help_request_replies#create` | `POST help_requests/:help_request_id/replies` | signed-in staff or requester | `current_user.help_requests or accessible_cohorts + learner_can_follow_up?` | Reply to visible cohort help request | `legacy_unscoped` |
| `help_requests#create` | `POST help_requests` | student | `current_user.enrollments + HelpRequestContext` | Own active enrollment's contextual help request | `legacy_unscoped` |
| `help_requests#index` | `GET help_requests` | signed-in, staff or requester for update | `current_user.help_requests or User#accessible_cohorts` | Own or taught-cohort help requests, all cohorts for admin | `legacy_unscoped` |
| `help_requests#show` | `GET help_requests/:id` | signed-in, staff or requester for update | `current_user.help_requests or accessible_cohorts + set_help_request` | Own or taught-cohort help requests; admin override | `cohort_gated` |
| `help_requests#update` | `PATCH/PUT help_requests/:id` | signed-in, staff or requester for update | `current_user.help_requests or accessible_cohorts + set_help_request` | Own or taught-cohort help requests; admin override | `cohort_gated` |
| `home_base/digests#show` | `GET home_base/digest` | Home Base agent token | `HomeBaseToken.authenticate + HomeBaseDigest` | Token owner, dashboard and cross-record digest using owner role | `legacy_unscoped` |
| `intervention_notes#create` | `POST interventions/:intervention_id/notes` | staff | `require_staff! + require_cohort_access!` | Intervention → enrollment → taught cohort | `cohort_gated` |
| `interventions#create` | `POST interventions` | staff | `require_staff! + set_intervention / require_cohort_access!` | Interventions in taught cohort enrollments | `cohort_gated` |
| `interventions#index` | `GET interventions` | staff | `require_staff! + User#accessible_cohorts` | Interventions in taught-cohort enrollments, all cohorts for admin | `legacy_unscoped` |
| `interventions#show` | `GET interventions/:id` | staff | `require_staff! + set_intervention / require_cohort_access!` | Interventions in taught cohort enrollments | `cohort_gated` |
| `interventions#update` | `PATCH/PUT interventions/:id` | staff | `require_staff! + set_intervention / require_cohort_access!` | Interventions in taught cohort enrollments | `cohort_gated` |
| `knowledge_check_attempts#create` | `POST knowledge_checks/:knowledge_check_id/attempts` | student | `authorize_content_block_write! + require_feature!` | Check through lesson and learner's enrollment | `cohort_gated` |
| `learner_extensions#create` | `POST enrollments/:enrollment_id/extensions` | staff via cohort scope | `set_enrollment + StaffCohortScope` | Enrollment in visible cohort and its extensions | `cohort_gated` |
| `learner_extensions#destroy` | `DELETE enrollments/:enrollment_id/extensions/:id` | staff via cohort scope | `set_enrollment + StaffCohortScope` | Enrollment in visible cohort and its extensions | `cohort_gated` |
| `learner_extensions#index` | `GET enrollments/:enrollment_id/extensions` | staff via cohort scope | `set_enrollment + StaffCohortScope` | Enrollment in visible cohort and its extensions | `cohort_gated` |
| `learner_extensions#update` | `PATCH/PUT enrollments/:enrollment_id/extensions/:id` | staff via cohort scope | `set_enrollment + StaffCohortScope` | Enrollment in visible cohort and its extensions | `cohort_gated` |
| `learner_nudges#index` | `GET enrollments/:enrollment_id/nudges` | staff via cohort scope | `StaffCohortScope#visible_cohorts + LearnerNudges` | Enrollment and its nudge history | `cohort_gated` |
| `learning_objectives#create` | `POST learning_objectives` | staff | `require_lesson_edit_access!` | Objective within editable curriculum | `cohort_gated` |
| `learning_objectives#destroy` | `DELETE learning_objectives/:id` | admin | `require_admin!` | Any learning objective by ID | `legacy_unscoped` |
| `learning_objectives#index` | `GET learning_objectives` | staff | `require_staff!` | Curriculum objectives by arbitrary curriculum ID | `legacy_unscoped` |
| `learning_objectives#update` | `PATCH/PUT learning_objectives/:id` | admin | `require_admin!` | Any learning objective by ID | `legacy_unscoped` |
| `learning_plans#show` | `GET enrollments/:enrollment_id/learning_plan` | staff | `require_staff! + set_enrollment + require_cohort_access!` | Enrollment's learning plan and revisions | `cohort_gated` |
| `learning_plans#update` | `PATCH/PUT enrollments/:enrollment_id/learning_plan` | staff | `require_staff! + set_enrollment + require_cohort_access!` | Enrollment's learning plan and revisions | `cohort_gated` |
| `lesson_assignments#create` | `POST enrollments/:enrollment_id/lesson_assignments` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `lesson_assignments#destroy` | `DELETE lesson_assignments/:id` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `lesson_assignments#index` | `GET enrollments/:enrollment_id/lesson_assignments` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `lesson_assignments#show` | `GET lesson_assignments/:id` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `lesson_assignments#update` | `PATCH/PUT lesson_assignments/:id` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `lesson_block_editors#show` | `GET lessons/:lesson_id/block_editor` | staff | `require_staff!` | Any lesson's block editing snapshot | `legacy_unscoped` |
| `lesson_block_editors#update` | `PATCH/PUT lessons/:lesson_id/block_editor` | staff | `require_staff! + require_lesson_edit_access!` | Block edits in authorized curriculum | `cohort_gated` |
| `lessons#archive` | `PATCH lessons/:id/archive` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#create` | `POST modules/:module_id/lessons` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#create_exercise` | `POST modules/:module_id/exercises` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#destroy` | `DELETE lessons/:id` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#duplicate` | `POST lessons/:id/duplicate` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#index` | `GET modules/:module_id/lessons` | staff | `require_staff!` | Any module's lessons | `legacy_unscoped` |
| `lessons#move` | `POST lessons/:id/move` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#restore` | `PATCH lessons/:id/restore` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#show` | `GET lessons/:id` | signed-in | `authorize_lesson_read! + LessonReadAccess` | Lesson by ID; staff read across curricula, students via enrollment and unlock | `legacy_unscoped` |
| `lessons#update` | `PATCH/PUT lessons/:id` | admin | `require_admin!` | Any lesson or module, including cross-module moves/copies | `legacy_unscoped` |
| `lessons#update_editor` | `PATCH lessons/:id/editor` | staff | `require_staff! + require_lesson_edit_access!` | Lesson editor write in authorized curriculum | `cohort_gated` |
| `message_attachments#presign` | `POST message_attachments/presign` | signed-in | `require_community_terms! + destination.can_post?` | S3 message upload for permitted channel/DM | `legacy_unscoped` |
| `message_preferences#update` | `PATCH message_preferences` | signed-in | `target.visible_to? + current_user.message_preferences` | Own preference on visible channel/DM | `legacy_unscoped` |
| `messages#create` | `POST channels/:channel_id/messages` | signed-in | `require_community_terms! + destination.can_post?` | Message in permitted channel with shared recipient fan-out | `legacy_unscoped` |
| `messages#create_direct` | `POST direct_conversations/:direct_conversation_id/messages` | signed-in | `require_community_terms! + destination.can_post?` | Message in permitted DM with participant-only delivery | `cohort_gated` |
| `messages#destination` | `GET messages/:id/destination` | signed-in | `set_available_message` | Message in visible channel/DM | `legacy_unscoped` |
| `messages#destroy` | `DELETE messages/:id` | signed-in | `message_channel_editable? + Message#editable_by?` | Delete message in an active visible destination as author or staff | `legacy_unscoped` |
| `messages#pin` | `PATCH messages/:id/pin` | staff in permitted channel | `message_channel_editable? + User#staff?` | Message pinned in visible channel | `legacy_unscoped` |
| `messages#react` | `POST messages/:id/reactions` | signed-in | `message_channel_writable? + require_community_terms!` | Own reaction in a writable conversation | `legacy_unscoped` |
| `messages#thread` | `GET messages/:id/thread` | signed-in | `set_available_message` | Message in visible channel/DM | `legacy_unscoped` |
| `messages#unpin` | `DELETE messages/:id/pin` | staff in permitted channel | `message_channel_editable? + User#staff?` | Message pinned in visible channel | `legacy_unscoped` |
| `messages#unreact` | `DELETE messages/:id/reactions` | signed-in | `message_channel_editable?` | Remove own reaction in visible conversation | `legacy_unscoped` |
| `messages#update` | `PATCH/PUT messages/:id` | signed-in | `message_channel_writable? + Message#editable_by?` | Edit message in an active writable destination as author or staff | `legacy_unscoped` |
| `messages_search#index` | `GET messages/search` | signed-in | `Channel.visible_for + DirectConversation.visible_for` | Messages in visible channels and DMs, with channels across all active workspaces for admin | `legacy_unscoped` |
| `mobile_push_tokens#create` | `POST mobile_push_tokens` | signed-in | `authenticate_user! + current_user device preferences` | Own device preferences/token registration and shared Expo config | `platform_global` |
| `mobile_push_tokens#destroy` | `DELETE mobile_push_tokens` | signed-in | `authenticate_user! + current_user device preferences` | Own device preferences/token registration and shared Expo config | `platform_global` |
| `mobile_push_tokens#show_config` | `GET mobile_push_tokens/config` | signed-in | `authenticate_user! + current_user device preferences` | Own device preferences/token registration and shared Expo config | `platform_global` |
| `mobile_push_tokens#update_preferences` | `PATCH mobile_push_tokens/preferences` | signed-in | `authenticate_user! + current_user device preferences` | Own device preferences/token registration and shared Expo config | `platform_global` |
| `module_assignments#create` | `POST enrollments/:enrollment_id/module_assignments` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `module_assignments#destroy` | `DELETE module_assignments/:id` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `module_assignments#index` | `GET enrollments/:enrollment_id/module_assignments` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `module_assignments#show` | `GET module_assignments/:id` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `module_assignments#update` | `PATCH/PUT module_assignments/:id` | staff | `require_staff! + authorize_enrollment_cohort!` | Assignment under taught cohort enrollment | `cohort_gated` |
| `modules#create` | `POST curricula/:curricula_id/modules` | admin | `require_admin!` | Any curriculum's module content and order | `legacy_unscoped` |
| `modules#destroy` | `DELETE modules/:id` | admin | `require_admin!` | Any curriculum's module content and order | `legacy_unscoped` |
| `modules#index` | `GET curricula/:curricula_id/modules` | staff | `require_staff!` | Any curriculum's modules | `legacy_unscoped` |
| `modules#reorder` | `POST curricula/:curricula_id/modules/reorder` | admin | `require_admin!` | Any curriculum's module content and order | `legacy_unscoped` |
| `modules#show` | `GET modules/:id` | signed-in | `authorize_module_read!` | Staff bypass, learners need curriculum enrollment and module access | `legacy_unscoped` |
| `modules#update` | `PATCH/PUT modules/:id` | admin | `require_admin!` | Any curriculum's module content and order | `legacy_unscoped` |
| `my_works#show` | `GET my_work` | student | `User#can_access_cohort? + MyWork` | Own enrollments, submissions and related learner work | `cohort_gated` |
| `notifications#index` | `GET notifications` | signed-in | `current_user.notifications` | Own inbox and read state | `platform_global` |
| `notifications#mark_all_read` | `PATCH notifications/mark_all_read` | signed-in | `current_user.notifications` | Own inbox and read state | `platform_global` |
| `notifications#mark_read` | `PATCH notifications/:id/read` | signed-in | `current_user.notifications` | Own inbox and read state | `platform_global` |
| `nudge_preferences#show` | `GET nudge_preferences` | signed-in | `authenticate_user! + current_user` | Own nudge preferences | `platform_global` |
| `nudge_preferences#update` | `PATCH nudge_preferences` | signed-in | `authenticate_user! + current_user` | Own nudge preferences | `platform_global` |
| `objective_alignments#update` | `PATCH/PUT lessons/:lesson_id/objective_alignments` | staff | `require_staff! + require_lesson_edit_access!` | Lesson and its curriculum objectives | `cohort_gated` |
| `observer_acknowledgements#show` | `GET observer_acknowledgement` | observer | Active observer membership in the selected school | Current copy and receipt status for that school and viewer | `school_scoped` |
| `observer_acknowledgements#accept` | `POST observer_acknowledgement/accept` | observer | Active observer membership in the selected school and current version | Writes one school-and-viewer receipt and audit event per version | `school_scoped` |
| `office_hours#create` | `POST cohorts/:cohort_id/office_hours` | staff | `authorize_cohort_teacher! + require_feature!` | Office hour under a taught cohort | `cohort_gated` |
| `office_hours#destroy` | `DELETE cohorts/:cohort_id/office_hours/:id` | staff | `authorize_cohort_teacher! + require_feature!` | Office hour under a taught cohort | `cohort_gated` |
| `office_hours#index` | `GET cohorts/:cohort_id/office_hours` | signed-in | `authorize_cohort_read! + require_feature!` | Cohort office hours | `cohort_gated` |
| `office_hours#update` | `PATCH/PUT cohorts/:cohort_id/office_hours/:id` | staff | `authorize_cohort_teacher! + require_feature!` | Office hour under a taught cohort | `cohort_gated` |
| `personal_paces#show` | `GET enrollments/:enrollment_id/pace` | signed-in owner or staff | `set_enrollment + require_cohort_access!` | Own enrollment pace or taught cohort participant | `cohort_gated` |
| `personal_paces#update` | `PATCH/PUT enrollments/:enrollment_id/pace` | staff | `set_enrollment + staff check` | Taught cohort enrollment pace | `cohort_gated` |
| `presence#create` | `POST presence` | signed-in | `authenticate_user! + current_user + PresenceBroadcastService` | Own last-seen timestamp plus the shared admin presence stream | `legacy_unscoped` |
| `private_meetings#create` | `POST private_meetings` | student | `require_student! + PrivateMeetingScheduler` | Own bookings and eligible cohort/config/slots | `cohort_gated` |
| `private_meetings#destroy` | `DELETE private_meetings/:id` | student | `require_student! + PrivateMeetingScheduler` | Own bookings and eligible cohort/config/slots | `cohort_gated` |
| `private_meetings#index` | `GET private_meetings` | student | `require_student! + PrivateMeetingScheduler` | Own bookings and eligible cohort/config/slots | `cohort_gated` |
| `private_meetings#update` | `PATCH/PUT private_meetings/:id` | student | `require_student! + PrivateMeetingScheduler` | Own bookings and eligible cohort/config/slots | `cohort_gated` |
| `profile#show` | `GET profile` | signed-in | `authenticate_user! + current_user` | Own account, preferences and profile | `platform_global` |
| `profile#update` | `PATCH profile` | signed-in | `authenticate_user! + current_user` | Own account, preferences and profile | `platform_global` |
| `progress#index` | `GET progress` | signed-in | `current_user.progresses + require_cohort_access!` | Own progress by accessible enrollment/cohort | `cohort_gated` |
| `progress#student` | `GET progress/student/:user_id` | staff | `require_staff! + require_cohort_access! + StaffCohortScope` | Progress for learners in taught cohorts | `cohort_gated` |
| `progress#update` | `PATCH progress` | student | `require_student! + authorize_content_block_write!` | Own block progress in an available lesson | `cohort_gated` |
| `push_subscriptions#config` | `GET push_subscriptions/config` | signed-in | `authenticate_user! + current_user.push_subscriptions` | Own web subscription/preferences and shared VAPID config | `platform_global` |
| `push_subscriptions#create` | `POST push_subscriptions` | signed-in | `authenticate_user! + current_user.push_subscriptions` | Own web subscription/preferences and shared VAPID config | `platform_global` |
| `push_subscriptions#destroy` | `DELETE push_subscriptions` | signed-in | `authenticate_user! + current_user.push_subscriptions` | Own web subscription/preferences and shared VAPID config | `platform_global` |
| `push_subscriptions#update_preferences` | `PATCH push_subscriptions/preferences` | signed-in | `authenticate_user! + current_user.push_subscriptions` | Own web subscription/preferences and shared VAPID config | `platform_global` |
| `push_subscriptions#update_web_preferences` | `PATCH push_subscriptions/web_preferences` | signed-in | `authenticate_user! + current_user.push_subscriptions` | Own web subscription/preferences and shared VAPID config | `platform_global` |
| `record_summaries#detail` | `GET records/:type/:id/detail` | staff via service | `RecordDetail.for` | Cohort record detail and global admin report/purchase branches | `legacy_unscoped` |
| `record_summaries#related` | `GET records/:type/:id/related` | signed-in | `RecordRelated.for` | Related authorized record graph, global staff branches | `legacy_unscoped` |
| `record_summaries#show` | `GET records/:type/:id/summary` | signed-in | `RecordSummary.for` | Type-specific records, including globally visible staff content and admin records | `legacy_unscoped` |
| `record_summaries#usage` | `GET records/:type/:id/usage` | staff via service | `RecordUsage.for` | Curriculum/module/lesson usage, assigned cohorts for instructors, all for admin | `legacy_unscoped` |
| `recordings#create` | `POST cohorts/:cohort_id/recordings` | staff | `require_staff! + authorize_cohort_access!` | Taught cohort's recordings, lesson links or S3 uploads | `cohort_gated` |
| `recordings#destroy` | `DELETE cohorts/:cohort_id/recordings/:id` | staff | `require_staff! + authorize_cohort_access!` | Taught cohort's recordings, lesson links or S3 uploads | `cohort_gated` |
| `recordings#index` | `GET cohorts/:cohort_id/recordings` | signed-in | `authorize_cohort_access! + recording availability` | Cohort recording and signed stream URL with learner access checks | `cohort_gated` |
| `recordings#lesson_options` | `GET cohorts/:cohort_id/recordings/lesson_options` | staff | `require_staff! + authorize_cohort_access!` | Taught cohort's recordings, lesson links or S3 uploads | `cohort_gated` |
| `recordings#presign` | `POST cohorts/:cohort_id/recordings_presign` | staff | `require_staff! + authorize_cohort_access!` | Taught cohort's recordings, lesson links or S3 uploads | `cohort_gated` |
| `recordings#reorder` | `PATCH cohorts/:cohort_id/recordings_reorder` | staff | `require_staff! + authorize_cohort_access!` | Taught cohort's recordings, lesson links or S3 uploads | `cohort_gated` |
| `recordings#show` | `GET cohorts/:cohort_id/recordings/:id` | signed-in | `authorize_cohort_access! + recording availability` | Cohort recording and signed stream URL with learner access checks | `cohort_gated` |
| `recordings#stream_url` | `GET cohorts/:cohort_id/recordings/:id/stream_url` | signed-in | `authorize_cohort_access! + recording availability` | Cohort recording and signed stream URL with learner access checks | `cohort_gated` |
| `recordings#update` | `PATCH/PUT cohorts/:cohort_id/recordings/:id` | staff | `require_staff! + authorize_cohort_access!` | Taught cohort's recordings, lesson links or S3 uploads | `cohort_gated` |
| `recovery_plan_check_ins#create` | `POST recovery_plans/:recovery_plan_id/check_ins` | staff | `require_staff! + require_cohort_access!` | Check-in under plan and enrollment in taught cohort | `cohort_gated` |
| `recovery_plans#create` | `POST recovery_plans` | staff | `require_staff! + set_plan / require_cohort_access!` | Plans attached to taught cohort enrollments | `cohort_gated` |
| `recovery_plans#index` | `GET recovery_plans` | staff | `require_staff! + User#accessible_cohorts` | Plans in taught-cohort enrollments, all cohorts for admin | `legacy_unscoped` |
| `recovery_plans#show` | `GET recovery_plans/:id` | staff | `require_staff! + set_plan / require_cohort_access!` | Plans attached to taught cohort enrollments | `cohort_gated` |
| `recovery_plans#update` | `PATCH/PUT recovery_plans/:id` | staff | `require_staff! + set_plan / require_cohort_access!` | Plans attached to taught cohort enrollments | `cohort_gated` |
| `resources#index` | `GET resources` | signed-in | `User#accessible_cohorts + enrollment read access` | Resource library over accessible cohorts, including all active cohorts for admin | `legacy_unscoped` |
| `rubrics#create` | `POST rubrics` | staff | `require_lesson_edit_access!` | Rubric through editable curriculum | `cohort_gated` |
| `rubrics#destroy` | `DELETE rubrics/:id` | admin | `require_admin!` | Any rubric by ID and its criteria | `legacy_unscoped` |
| `rubrics#index` | `GET rubrics` | staff | `require_staff!` | Rubrics for any curriculum ID | `legacy_unscoped` |
| `rubrics#update` | `PATCH/PUT rubrics/:id` | admin | `require_admin!` | Any rubric by ID and its criteria | `legacy_unscoped` |
| `safety_user_blocks#index` | `GET safety/user_blocks` | admin | `require_admin!` | Global user block relationships | `legacy_unscoped` |
| `school_identities#show` | `GET school_identity` | admin | `require_admin!` | Brand and recipient-visible From line for the implicitly resolved school | `school_scoped` |
| `school_sending#release` | `POST school_sending/release` | admin | `require_admin! + SchoolSendHold.active_for(selected school)` | The selected school's active send hold (W5-SEND-BUDGET) | `school_scoped` |
| `school_sending#show` | `GET school_sending` | staff | `require_staff!` | The selected school's send hold, budget counters, failure signals and alerts (W5-SIGNALS) | `school_scoped` |
| `schools#index` | `GET schools` | platform owner | `require_platform_owner!` (configured account ID if activated, email-listed admin otherwise) | Every school's brand fields (W3-A) | `platform_global` |
| `schools#show` | `GET schools/:id` | platform owner | `require_platform_owner!` | One school's brand fields | `platform_global` |
| `schools#update` | `PATCH/PUT schools/:id` | platform owner | `require_platform_owner!`; CSG read-only | One non-CSG school's brand fields | `platform_global` |
| `search#index` | `GET search` | signed-in | `RecordSearch#call` | Visible records by type; unpartitioned admin catalog and staff directory branches | `legacy_unscoped` |
| `sessions#create` | `POST sessions` | signed-in | `authenticate_user! + current_user.enrollments` | Own identity/session and enrollment list plus singleton school settings | `legacy_unscoped` |
| `staff_private_meeting_configs#create` | `POST staff/private_meeting_configs` | admin | `require_admin! + instructor.can_teach_cohort?` | Any cohort and its assigned instructor's meeting configuration | `legacy_unscoped` |
| `staff_private_meeting_slots#create` | `POST staff/private_meeting_slots` | staff | `require_staff! + can_manage?` | Slots for owning instructor in taught cohort or admin | `cohort_gated` |
| `staff_private_meeting_slots#destroy` | `DELETE staff/private_meeting_slots/:id` | staff | `require_staff! + can_manage?` | Slots for owning instructor in taught cohort or admin | `cohort_gated` |
| `staff_private_meetings#index` | `GET staff/private_meetings` | staff | `require_staff! + instructor ownership for non-admin` | Bookings for assigned instructor or school-wide admin | `legacy_unscoped` |
| `staff_private_meetings#update` | `PATCH staff/private_meetings/:id` | staff | `require_staff! + instructor ownership for non-admin` | Bookings for assigned instructor or school-wide admin | `legacy_unscoped` |
| `student_communications#show` | `GET progress/student/:user_id/communication` | staff | `require_staff! + StaffCohortScope#visible_cohorts` | Enrollment contact/activity projection in taught cohort | `cohort_gated` |
| `student_recordings#index` | `GET recordings` | signed-in | `User#accessible_cohorts + enrollment recording availability` | Library over accessible cohorts; admin can read across cohorts | `legacy_unscoped` |
| `submission_audits#index` | `GET submission_audits` | admin | `require_admin! + SubmissionAudit.candidate? on update` | School-wide audit queue and exercise review metadata | `legacy_unscoped` |
| `submission_audits#update` | `PATCH/PUT submission_audits/:id` | admin | `require_admin! + SubmissionAudit.candidate? on update` | School-wide audit queue and exercise review metadata | `legacy_unscoped` |
| `submission_batches#create` | `POST submissions/batch_grade` | staff | `require_staff! + StaffCohortScope / SubmissionBatchGrade` | Batch submissions; taught cohort scope for instructor, admin across cohorts | `legacy_unscoped` |
| `submission_batches#show` | `GET submissions/batch_review` | staff | `require_staff! + StaffCohortScope / SubmissionBatchGrade` | Batch submissions; taught cohort scope for instructor, admin across cohorts | `legacy_unscoped` |
| `submission_github_checks#create` | `POST submissions/:submission_id/github_checks` | staff via cohort policy | `authorize_read! + User#can_teach_cohort?` | Submission check refresh in taught cohort | `cohort_gated` |
| `submission_github_checks#show` | `GET submissions/:submission_id/github_checks` | signed-in | `authorize_read! + require_feature!` | Own submission or staff in taught cohort, and its checks | `cohort_gated` |
| `submissions#create` | `POST submissions` | student for create, owner for update | `require_student! / submission owner + enrollment/lesson checks` | Own submission under enrollment and accessible exercise block | `legacy_unscoped` |
| `submissions#evaluate_grade_suggestion` | `POST submissions/:id/evaluate_grade_suggestion` | staff | `require_staff! + StaffCohortScope#visible?` | Issue retry or grade suggestion for submission in taught cohort | `cohort_gated` |
| `submissions#github_issue` | `GET submissions/:id/github_issue` | staff | `require_staff! + authorize_submission_cohort!` | Submission grade or GitHub issue for taught cohort | `cohort_gated` |
| `submissions#grade` | `PATCH submissions/:id/grade` | staff | `require_staff! + authorize_submission_cohort!` | Submission grade or GitHub issue for taught cohort | `cohort_gated` |
| `submissions#index` | `GET submissions` | signed-in | `User#accessible_cohorts + require_cohort_access!` | Own submission or staff submission list; admin can aggregate all cohort enrollments | `legacy_unscoped` |
| `submissions#retry_github_issue` | `POST submissions/:id/retry_github_issue` | staff | `require_staff! + StaffCohortScope#visible?` | Issue retry or grade suggestion for submission in taught cohort | `cohort_gated` |
| `submissions#show` | `GET submissions/:id` | signed-in | `authorize_submission_read!` | Owner's submission or staff with access to enrollment cohort | `cohort_gated` |
| `submissions#update` | `PATCH/PUT submissions/:id` | student for create, owner for update | `require_student! / submission owner + enrollment/lesson checks` | Own submission under enrollment and accessible exercise block | `cohort_gated` |
| `support_queue#show` | `GET support_queue` | staff | `User#staff? + require_cohort_access! + SupportQueueProjection` | Help/intervention queue over permitted cohorts, admin can aggregate all | `legacy_unscoped` |
| `team_members#show` | `GET team_members/:id` | admin | `require_admin!` | Platform-wide staff, cohort assignments and invitations | `legacy_unscoped` |
| `transcriptions#create` | `POST transcriptions` | signed-in | `authenticate_user! + VoiceTranscriptionRateLimiter` | Caller audio transcription, shared external provider | `platform_global` |
| `uploads#abandon` | `DELETE uploads/abandon` | staff | `require_staff! + authorize_curriculum_upload! + S3 key checks` | Shared bucket upload and cleanup; optional authorized curriculum/cohort | `legacy_unscoped` |
| `uploads#multipart_abort` | `DELETE uploads/multipart/abort` | staff | `require_staff! + authorize_curriculum_upload! + S3 key checks` | Shared bucket upload and cleanup; optional authorized curriculum/cohort | `legacy_unscoped` |
| `uploads#multipart_complete` | `POST uploads/multipart/complete` | staff | `require_staff! + authorize_curriculum_upload! + S3 key checks` | Shared bucket upload and cleanup; optional authorized curriculum/cohort | `legacy_unscoped` |
| `uploads#multipart_initiate` | `POST uploads/multipart/initiate` | staff | `require_staff! + authorize_curriculum_upload! + S3 key checks` | Shared bucket upload and cleanup; optional authorized curriculum/cohort | `legacy_unscoped` |
| `uploads#multipart_part_url` | `POST uploads/multipart/part_url` | staff | `require_staff! + authorize_curriculum_upload! + S3 key checks` | Shared bucket upload and cleanup; optional authorized curriculum/cohort | `legacy_unscoped` |
| `user_blocks#create` | `POST user_blocks` | signed-in | `visible_to_current_user? (staff bypass)` | Own block for another user visible in shared workspace | `legacy_unscoped` |
| `user_blocks#destroy` | `DELETE user_blocks/:blocked_user_id` | signed-in | `current_user.user_blocks` | Own user block list | `platform_global` |
| `user_blocks#index` | `GET user_blocks` | signed-in | `current_user.user_blocks` | Own user block list | `platform_global` |
| `users#create` | `POST users` | admin | `require_admin!` | Any account, role, archive and invitations | `legacy_unscoped` |
| `users#destroy` | `DELETE users/:id` | admin | `require_admin!` | Any account, role, archive and invitations | `legacy_unscoped` |
| `users#index` | `GET users` | staff | `require_staff! + instructor cohort/peer filter` | User directory, admins visible to instructors and global account view for admin | `legacy_unscoped` |
| `users#resend_invite` | `POST users/:id/resend_invite` | admin | `require_admin!` | Any account, role, archive and invitations | `legacy_unscoped` |
| `users#show` | `GET users/:id` | staff | `require_staff! + instructor cohort/peer filter` | User directory, admins visible to instructors and global account view for admin | `legacy_unscoped` |
| `users#unarchive` | `PATCH users/:id/unarchive` | admin | `require_admin!` | Any account, role, archive and invitations | `legacy_unscoped` |
| `users#update` | `PATCH/PUT users/:id` | admin | `require_admin!` | Any account, role, archive and invitations | `legacy_unscoped` |
| `watch_progresses#cohort_lesson_video_progress` | `GET cohorts/:cohort_id/lesson_video_progress` | staff | `require_cohort_access!` | Cohort progress in recordings and lesson videos | `cohort_gated` |
| `watch_progresses#cohort_progress` | `GET cohorts/:cohort_id/watch_progress` | staff | `require_cohort_access!` | Cohort progress in recordings and lesson videos | `cohort_gated` |
| `watch_progresses#student_lesson_video_progress` | `GET watch_progress/student/:user_id/lesson_videos` | staff | `require_staff! + StaffCohortScope#visible_cohorts` | Learner recording and video progress in visible enrollments | `legacy_unscoped` |
| `watch_progresses#student_progress` | `GET watch_progress/student/:user_id` | staff | `require_staff! + StaffCohortScope#visible_cohorts` | Learner recording and video progress in visible enrollments | `legacy_unscoped` |
| `watch_progresses#update` | `PATCH watch_progress` | student | `require_student! + enrollment recording availability` | Own recording watch progress in accessible cohort | `cohort_gated` |
| `web_handoffs#create` | `POST web_handoffs` | signed-in, role-gated destinations | `WebHandoffDestination.supported? + User#admin? / User#staff?` | Own Clerk handoff to allowlisted web path | `platform_global` |
| `weekly_plans#show` | `GET weekly_plan` | student | `User#can_access_cohort? + WeeklyPlanProjection` | Own enrollment and weekly learning plan | `cohort_gated` |
| `workspace_memberships#create` | `POST workspaces/:workspace_id/memberships` | admin | `require_admin! + set_workspace` | Any community workspace and membership list | `legacy_unscoped` |
| `workspace_memberships#destroy` | `DELETE workspaces/:workspace_id/memberships/:id` | admin | `require_admin! + set_workspace` | Any community workspace and membership list | `legacy_unscoped` |
| `workspaces#create` | `POST workspaces` | admin | `require_admin!` | Any community workspace settings | `legacy_unscoped` |
| `workspaces#index` | `GET workspaces` | signed-in | `Workspace.visible_for` | Accessible workspaces, including all active workspaces for admin | `legacy_unscoped` |
| `workspaces#show` | `GET workspaces/:id` | signed-in | `Workspace#visible_to?` | Cohort or shared community workspace and its listed members | `legacy_unscoped` |
| `workspaces#update` | `PATCH/PUT workspaces/:id` | admin | `require_admin!` | Any community workspace settings | `legacy_unscoped` |

### Health and Rack endpoints

| Action | Method and path | Auth | Current policy | Record reached | Scope |
| --- | --- | --- | --- | --- | --- |
| `action_cable/connection#connect` | `GET upgrade /cable` | single-use Cable token | `ApplicationCable::Connection#verified_user + channel subscription policies` | Current user connection and per-channel subscriptions | `platform_global` |
| `github_webhook_endpoint#call` | `POST /api/v1/webhooks/github` | GitHub signature | `GithubWebhookReceiver#valid_signature?` | Delivery ledger, connected installation, repository bindings and check runs | `webhook` |
| `resend_mail_webhook_endpoint#call` | `POST /api/v1/webhooks/resend` | Resend/Svix signature | Fresh timestamp, constant-time signature check and unique Svix ID | Stores verified events even if the accepted send has yet to be recorded. Suppression and count reads match the provider delivery ID and recipient digest to a school-owned send | `webhook` |
| `health#show` | `GET /health` | public | `none (liveness)` | Platform liveness | `public` |
| `rails/health#show` | `GET /up` | public | `Rails boot health` | Platform boot health | `public` |
| `readiness#show` | `GET /api/v1/ready` | public | `none (readiness)` | Platform database and queue readiness | `public` |

## Models and tables

The primary schema has 90 application tables. The queue schema repeats the
11 Solid Queue tables in the primary schema. The cache schema adds one
Solid Cache table. The school column describes the proposed ownership path.

| Table | Model | Owner | Current ownership path | School boundary |
| --- | --- | --- | --- | --- |
| `activity_events` | `ActivityEvent` | Mixed | Optional cohort plus actor and subject users, polymorphic activity subject | Derive for cohort events. Store school for school-level events and explicitly define platform account events. |
| `agent_posting_tokens` | `AgentPostingToken` | User | User owner | Derive user identity. Bind posting credentials to a school membership where the token is school-specific. |
| `announcements` | `Announcement` | Mixed | Optional cohort plus author; global audience has no parent | Derive for cohort audience. Give school-wide announcements a school key. |
| `auth_sessions` | `AuthSession` | User | User and issuer-derived session digest | Keep as identity-level records. |
| `authoring_clones` | `AuthoringClone` | Mixed | User plus source/result kind and IDs in clone ledger | Derive from source/result for existing records; persist school on operation ledger if references can disappear. |
| `cable_token_nonces` | `CableTokenNonce` | User | User | Keep user-bound nonce. Carry school context when issuing school-limited connection tokens. |
| `certificates` | `Certificate` | Cohort | Enrollment → cohort; issuing and revoking users | Derive through enrollment. Preserve issuer identity on public verification. |
| `channel_read_states` | `ChannelReadState` | Mixed | Channel → workspace and reader user | Derive via channel; enforce same-school membership. |
| `channels` | `Channel` | Mixed | Workspace; optional cohort | Derive through workspace. Keep cohort and workspace consistent. |
| `clerk_identities` | `ClerkIdentity` | User | User and issuer + Clerk subject | Keep identity-level. School access comes from membership after sign-in. |
| `cohort_doc_revisions` | `CohortDocRevision` | Cohort | Cohort file → cohort | Derive. |
| `cohort_file_comments` | `CohortFileComment` | Cohort | Cohort file → cohort, author user | Derive. |
| `cohort_file_versions` | `CohortFileVersion` | Cohort | Cohort file → cohort, uploader user | Derive. |
| `cohort_files` | `CohortFile` | Cohort | Cohort plus optional student and source file/template | Derive; validate source paths when copying. |
| `cohort_instructor_assignments` | `CohortInstructorAssignment` | Cohort | Cohort and instructor user | Derive; enforce compatible school membership. |
| `cohort_module_schedules` | `CohortModuleSchedule` | Cohort | Cohort and module → curriculum | Derive; verify module is from that cohort's course. |
| `cohort_module_submission_windows` | `CohortModuleSubmissionWindow` | Cohort | Cohort and module → curriculum | Derive; verify module is from that cohort's course. |
| `cohorts` | `Cohort` | Cohort | Cohort root; curriculum and optional support instructor | Direct school key. Check the curriculum and instructor membership against it. |
| `content_blocks` | `ContentBlock` | Course | Lesson → module → curriculum; optional rubric | Derive. |
| `content_redirects` | `ContentRedirect` | Cohort | Curriculum copy and cohort; old/new content identifiers | Derive; require source and destination in the authorized boundary. |
| `content_reports` | `ContentReport` | Mixed | Reporter and reported users; optional message → destination | Derive for reports with a message when possible. Store a school for person-only reports and school moderation. |
| `course_purchases` | `CoursePurchase` | Cohort | Cohort and buyer user | Derive; resolve Stripe account before lookup if provisioning splits accounts. |
| `curricula` | `Curriculum` | Course | Curriculum root, associated cohorts may be empty | Direct school key. Define any shared template library as a separate explicit policy. |
| `curriculum_copies` | `CurriculumCopy` | Cohort | Cohort plus source and copied curricula | Derive via target cohort. Authorize source independently. |
| `curriculum_files` | `CurriculumFile` | Course | Curriculum template | Derive. |
| `curriculum_resources` | `CurriculumResource` | Course | Curriculum | Derive. |
| `data_deletion_requests` | `DataDeletionRequest` | User | Requesting user and resolution actor | Keep identity-level for full account deletion. School-local deletion needs a separate explicit target. |
| `direct_conversation_members` | `DirectConversationMember` | Mixed | Conversation → workspace and member user | Derive via conversation and workspace. |
| `direct_conversations` | `DirectConversation` | Mixed | Workspace; optional cohort | Derive via workspace. Enforce participant school membership. |
| `enrollment_restarts` | `EnrollmentRestart` | Cohort | Cohort and student, optional enrollment | Derive from cohort. |
| `enrollments` | `Enrollment` | Cohort | Cohort and learner user | Derive; require compatible school membership. |
| `exercise_check_policies` | `ExerciseCheckPolicy` | Course | Content block → lesson → curriculum | Derive. |
| `expo_push_receipts` | `ExpoPushReceipt` | User | Mobile push token → user | Keep provider receipt user/device-bound. Preserve event school context separately for routing. |
| `feature_switch_changes` | `FeatureSwitchChange` | Mixed | Optional cohort; administrator actor | Derive for overrides. Store school for school-level changes. |
| `feedback_snippets` | `FeedbackSnippet` | Mixed | Creator user; library is shared by staff | Direct school key for each school library. Creator remains provenance. |
| `github_app_installations` | `GithubAppInstallation` | Cohort | Cohort | Derive. Make installation routing capable of identifying the authorized cohort(s). |
| `github_check_runs` | `GithubCheckRun` | Mixed | Submission → enrollment/cohort when present, else block/course and user | Derive using canonical submission path. |
| `github_issue_deliveries` | `GithubIssueDelivery` | Cohort | Enrollment → cohort; submission, block and optional binding | Derive; validate all references against enrollment. |
| `github_reconciliation_states` | `GithubReconciliationState` | Cohort | Binding → enrollment → cohort | Derive. |
| `github_repository_bindings` | `GithubRepositoryBinding` | Cohort | Enrollment → cohort; installation and optional module | Derive and validate related records. |
| `github_webhook_deliveries` | `GithubWebhookDelivery` | Global | Provider delivery ID and payload before business-record routing | Keep as provider ledger. Namespace provider/account ID if using multiple GitHub Apps. |
| `help_request_replies` | `HelpRequestReply` | Cohort | Help request → cohort and author user | Derive. |
| `help_requests` | `HelpRequest` | Cohort | Cohort and student; optional staff owner | Derive. |
| `home_base_tokens` | `HomeBaseToken` | User | User owner | Derive user identity. Bind digest authorization to school membership. |
| `intervention_notes` | `InterventionNote` | Cohort | Intervention → enrollment → cohort | Derive. |
| `interventions` | `Intervention` | Cohort | Enrollment → cohort, optional help request and staff owner | Derive. |
| `knowledge_check_attempts` | `KnowledgeCheckAttempt` | Mixed | Optional enrollment → cohort; check → block → course and user | Prefer enrollment, fall back to course for legacy rows. |
| `knowledge_checks` | `KnowledgeCheck` | Course | Content block → lesson → curriculum and optional objective | Derive. |
| `learner_extensions` | `LearnerExtension` | Cohort | Enrollment → cohort; optional lesson/module | Derive. |
| `learner_nudges` | `LearnerNudge` | Cohort | Enrollment → cohort | Derive. |
| `learning_objectives` | `LearningObjective` | Course | Curriculum | Derive. |
| `learning_plan_revisions` | `LearningPlanRevision` | Cohort | Learning plan → enrollment → cohort | Derive. |
| `learning_plans` | `LearningPlan` | Cohort | Enrollment → cohort | Derive. |
| `lesson_assignments` | `LessonAssignment` | Cohort | Enrollment → cohort and lesson | Derive. |
| `lesson_recordings` | `LessonRecording` | Cohort | Recording → cohort and lesson via curriculum | Derive via recording; validate lesson's course. |
| `lessons` | `Lesson` | Course | Module → curriculum | Derive. |
| `message_attachments` | `MessageAttachment` | Mixed | Message → channel or DM → workspace | Derive. |
| `message_preferences` | `MessagePreference` | Mixed | User and polymorphic channel/DM target → workspace | Derive via target. |
| `message_reactions` | `MessageReaction` | Mixed | Message → channel or DM → workspace and user | Derive. |
| `messages` | `Message` | Mixed | Channel or DM → workspace, author and optional cross-record source | Derive via destination; enforce school compatibility for references and mention fan-out. |
| `mobile_push_tokens` | `MobilePushToken` | User | User and device | Keep user/device registration centrally; school context belongs to the event. |
| `module_assignments` | `ModuleAssignment` | Cohort | Enrollment → cohort and module | Derive. |
| `modules` | `CurriculumModule` | Course | Curriculum | Derive. |
| `notifications` | `Notification` | Mixed | Recipient user, optional polymorphic notifiable and actor | Derive from typed targets where durable; tag school-generated notices with durable school context. |
| `objective_alignments` | `ObjectiveAlignment` | Course | Lesson → module → curriculum, objective and optional block | Derive via lesson; enforce aligned records in same course. |
| `observer_acknowledgements` | `ObserverAcknowledgement` | School | Required school and user foreign keys | Direct school key. Scope to the active observer's school and user. |
| `office_hours` | `OfficeHour` | Cohort | Cohort and optional creator | Derive. |
| `ownership_stamp_entries` | `OwnershipStampEntry` | Global | Operator ledger: one row per row the OK B stamp wrote (table name, row ID) | Stays global; the stamped row carries the school. |
| `ownership_stamp_runs` | `OwnershipStampRun` | Global | Operator ledger: one row per stamp or unstamp apply | Stays global. |
| `pending_s3_deletions` | `PendingS3Deletion` | Global | Object key and cleanup metadata; original row may be deleted | Persist storage routing context if buckets/accounts differ. Cleanup must use the correct object namespace. |
| `private_meeting_booking_events` | `PrivateMeetingBookingEvent` | Cohort | Booking → cohort and acting user | Derive. |
| `private_meeting_bookings` | `PrivateMeetingBooking` | Cohort | Cohort, enrollment, slot, instructor and student | Derive via cohort; validate references. |
| `private_meeting_configs` | `PrivateMeetingConfig` | Cohort | Cohort and instructor | Derive. |
| `private_meeting_slots` | `PrivateMeetingSlot` | Cohort | Meeting config → cohort and instructor | Derive. |
| `progresses` | `Progress` | Mixed | Optional enrollment → cohort; user and content block → course | Prefer enrollment, fall back to course for legacy rows. |
| `push_subscriptions` | `PushSubscription` | User | User and endpoint | Keep device registration centrally; school context belongs to the event. |
| `recordings` | `Recording` | Cohort | Cohort and optional uploader | Derive. |
| `recovery_plan_check_ins` | `RecoveryPlanCheckIn` | Cohort | Recovery plan → enrollment → cohort | Derive. |
| `recovery_plans` | `RecoveryPlan` | Cohort | Enrollment → cohort and optional restart/intervention | Derive. |
| `rubric_criteria` | `RubricCriterion` | Course | Rubric → curriculum and optional objective | Derive. |
| `rubrics` | `Rubric` | Course | Curriculum | Derive. |
| `scheduled_notification_attempts` | `ScheduledNotificationAttempt` | Mixed | Task and delivery key, no foreign-key parent | Key school-specific delivery claims by school or canonical school-owned delivery ID. |
| `scheduled_task_runs` | `ScheduledTaskRun` | Global | One checkpoint per task name; advisory scheduler key is shared | Use per-school checkpoints for school-local tasks. Shared provider maintenance can remain global. |
| `school_settings` | `SchoolSetting` | Global | Singleton without a school row | Direct school key with one row per school. |
| `submission_audit_reviews` | `SubmissionAuditReview` | Course | Content block → lesson → curriculum and reviewer user | Derive from block. |
| `submission_criterion_results` | `SubmissionCriterionResult` | Mixed | Submission and rubric criterion → course | Derive via submission and validate criterion owner. |
| `submission_grade_suggestions` | `SubmissionGradeSuggestion` | Cohort | Submission plus required enrollment → cohort, block and optional policy | Derive via enrollment. |
| `submissions` | `Submission` | Mixed | Optional enrollment → cohort; user and content block → course | Prefer enrollment, fall back to course for legacy rows. |
| `user_blocks` | `UserBlock` | User | Blocker and blocked users | Keep mutual safety identity-level if platform policy requires it. Add school context if policy limits blocks to a school. |
| `users` | `User` | User | Platform identity root; global role, profile and external identifiers | Derive school access via membership. Move school role and school-specific profile fields to school-owned records. |
| `watch_progresses` | `WatchProgress` | Cohort | Recording → cohort, watcher user | Derive via recording. |
| `workspace_memberships` | `WorkspaceMembership` | Mixed | Workspace and member user | Derive via workspace; require school membership. |
| `workspaces` | `Workspace` | Mixed | Class workspace → cohort; community workspace has no cohort | Derive for class workspaces. Give community workspaces a school key. |
| `solid_cache_entries` | Solid Cache internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_blocked_executions` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_claimed_executions` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_failed_executions` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_jobs` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_pauses` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_processes` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_ready_executions` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_recurring_executions` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_recurring_tasks` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_scheduled_executions` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |
| `solid_queue_semaphores` | Solid Queue internal | Infrastructure | Platform infrastructure | Shared storage. Carry school context in job payloads or cache keys where relevant. |

`ApplicationRecord`, `MessageDeliveryLockRecord`, and `ScheduledTaskLockRecord`
are abstract. The last two supply separate database connections for advisory
locks. `MessageReadCursor` and the concerns under `app/models/concerns` have no tables.

## Jobs, mail and schedules

The [deployment runbook](DEPLOYMENT.md#scheduled-work--hourly-render-cron-as-6-w91)
describes inline Active Job for ordinary production requests, a dedicated
in-process async adapter for announcement fan-out, and an hourly Render cron.
See [production.rb](../api/config/environments/production.rb),
[queue.yml](../api/config/queue.yml) and [recurring.yml](../api/config/recurring.yml)
for the queue and historical worker settings. There is Solid Queue configuration
and no Sidekiq setup. Live dashboard state was outside scope.

| Job | Data and destination | School-specific dependency |
| --- | --- | --- |
| [AdminAlertJob](../api/app/jobs/admin_alert_job.rb) | Safety, deletion or purchase record to admin recipients via notification and push | Role-based recipient selection spans the school-less admin population |
| [AnnouncementFanoutJob](../api/app/jobs/announcement_fanout_job.rb) | Announcement audience to notifications and push | Global announcements can fan out beyond a cohort |
| [ExpoPushReceiptJob](../api/app/jobs/expo_push_receipt_job.rb) | Due Expo receipts and device tokens | Shared Expo project and device identity |
| [InterventionFollowUpJob](../api/app/jobs/intervention_follow_up_job.rb) | Due intervention follow-ups to applicable staff via web/Expo push | School-local date and globally selected reminder set |
| [MessageDeliveryRecoveryJob](../api/app/jobs/message_delivery_recovery_job.rb) | Pending delivery state across channel/DM destinations | Derive from destination workspace |
| [MessageMentionEmailJob](../api/app/jobs/message_mention_email_job.rb) | Message and mentioned recipients via Resend | Shared school From, brand and link origin |
| [MessageNotificationEmailJob](../api/app/jobs/message_notification_email_job.rb) | Message and notification IDs via Resend | Shared school From, brand and link origin |
| [PushNotificationJob](../api/app/jobs/push_notification_job.rb) | Typed record and notification IDs via Web Push and Expo | Shared provider config. Preserve event school context through device delivery |
| [ReadReceiptBroadcastJob](../api/app/jobs/read_receipt_broadcast_job.rb) | Destination and reader through Action Cable | Inherits channel/DM workspace boundary |
| [ScheduledTickJob](../api/app/jobs/scheduled_tick_job.rb) | Invokes shared scheduled registry | School clock, singleton task checkpoints and global lock |
| [SendUserInviteEmailJob](../api/app/jobs/send_user_invite_email_job.rb) | User, inviter and invitation URL via Resend | Shared school From, brand and link origin |
| [SubmissionNotificationJob](../api/app/jobs/submission_notification_job.rb) | Submission event to learner and applicable staff | Derive from enrollment/cohort. Legacy submissions may lack enrollment |

[ApplicationJob](../api/app/jobs/application_job.rb) is the base class. There
are 12 concrete jobs. Action Mailer is disabled in
[application.rb](../api/config/application.rb#L10). Two mail services send via
Resend.

| Service | Messages | CSG coupling |
| --- | --- | --- |
| [NotificationEmailService](../api/app/services/notification_email_service.rb) | Daily unlock, learner nudge, redo request, mention and message notification | SchoolBrand supplies subject, footer and sender. FrontendUrlResolver supplies links. Some event tags use `csg_learn` |
| [UserInviteEmailService](../api/app/services/user_invite_email_service.rb) | Account invitation and course names | Same sender/link config, `csg_learn` tag and fixed invitation template styling |

`SchoolBrand.email_sender` reads `RESEND_FROM_EMAIL` or `MAILER_FROM_EMAIL`
and preserves the configured display name unless `EMAIL_SENDER_NAME` is set.
The From address and name come from environment configuration. Resend uses one
deployment API key. [SchoolBrand](../api/lib/school_brand.rb#L36) · [Resend initializer](../api/config/initializers/resend.rb)

### Recurring work

| Entry point | Schedule and ownership |
| --- | --- |
| Render `scheduled:tick` | Hourly, executes the nine tasks below. Shared advisory locks and `ScheduledTaskRun` checkpoints keyed by task name |
| Solid Queue `scheduled_tick` | Historical hourly route to the same registry via `ScheduledTickJob` |
| Solid Queue `message_delivery_recovery` | Historical every-minute recovery job. Outside the Render tick |
| GitHub Actions [Production Health](../.github/workflows/production-health.yml) | Hourly at minute 17 UTC, checks fixed CSG Render liveness and readiness URLs |

| [ScheduledTick task](../api/app/services/scheduled_tick.rb#L25) | Data, cadence and shared config |
| --- | --- |
| `scheduled_updates` | Hourly, due draft announcements and audience fan-out |
| `intervention_follow_ups` | Daily at 08:00 school time, due intervention reminders |
| `daily_unlocks` | Daily at configured school-local hour, defaults to 07:00, enrollment unlocks and Resend |
| `expo_push_receipts` | Hourly, shared receipt backlog |
| `learner_nudges` | Hourly, enrollment reminders with school-local quiet hours and Guam-specific copy |
| `s3_cleanup_retries` | Hourly, pending cohort file uploads and deferred object deletion in shared storage |
| `github_webhook_retention` | Hourly, shared delivery ledger retention |
| `github_reconciliation` | Hourly, opted-in bindings, webhook replay, checks and grade suggestions |
| `github_issue_deliveries` | Hourly, issue create/close intents for opted-in cohorts. Deduplication marker uses `csg-delivery` |

### Rake entry points

| Source | Tasks | Ownership and fixed values |
| --- | --- | --- |
| [agent_posting_tokens.rake](../api/lib/tasks/agent_posting_tokens.rake) | `agent_posting:tokens:create`, `agent_posting:tokens:revoke` | User/token ID. `csg_ap_` credential namespace |
| [home_base_tokens.rake](../api/lib/tasks/home_base_tokens.rake) | `home_base:tokens:create`, `home_base:tokens:revoke` | User/token ID. `csg_hb_` credential namespace |
| [clerk_transition.rake](../api/lib/tasks/clerk_transition.rake) | `clerk:backfill_identities`, `clerk:provision_production_users` | Platform identity backfill and Clerk issuer/secret selection, no school filter |
| [cohort_staff_owners.rake](../api/lib/tasks/cohort_staff_owners.rake) | `cohort_staff_owners:audit` | Global cohort support-owner audit |
| [course_packages.rake](../api/lib/tasks/course_packages.rake) | `course_packages:convert_markdown` | File conversion with no school record |
| [curriculum.rake](../api/lib/tasks/curriculum.rake) | `curriculum:import_prework`, `curriculum:import_csv` | Fixed `CSG Full-Stack Bootcamp 2026` curriculum |
| [curriculum_repair_20261119.rake](../api/lib/tasks/curriculum_repair_20261119.rake) | `curriculum:repair_20261119:{copy_reference_snapshot,copy_references,snapshot,repoint,run}` | Dated CSG repair with fixed IDs, GitHub orgs, assets and wording |
| [import_cohort_data.rake](../api/lib/tasks/import_cohort_data.rake) | `cohort:import`, `cohort:import_issue_urls`, `prework_grader:import_archive` | Fixed bootcamp curriculum for cohort import, CSG archive format and explicit target IDs for archive import |
| [migration_safety.rake](../api/lib/tasks/migration_safety.rake) | `db:migration_connection_check` | Deployment-wide database migration connection guard |
| [notifications.rake](../api/lib/tasks/notifications.rake) | `notifications:send_daily_unlocks` | Manual daily unlock. Shared school clock and delivery state |
| [apply_submission_audit_20261118.rake](../api/lib/tasks/ops/apply_submission_audit_20261118.rake) | `ops:apply_submission_audit_20261118`, `ops:export_submission_audit_baseline` | Dated CSG exercise audit with fixed alumni library name |
| [scheduled.rake](../api/lib/tasks/scheduled.rake) | `scheduled:tick`, `scheduled:status`, `scheduled:baseline_follow_ups` | Shared checkpoints, global follow-up baseline and school clock |
| [solid_queue_safety.rake](../api/lib/tasks/solid_queue_safety.rake) | `operations:stale_queue_report`, `operations:purge_stale_queue` | Shared queue infrastructure |

### Action Cable

The mount uses `CableToken.consume` and rejects archived users. The channel
base class adds no policy. The production channel prefix is
`csg_learning_platform_production`. [Connection](../api/app/channels/application_cable/connection.rb) · [Cable config](../api/config/cable.yml#L17)

| Channel | Current boundary |
| --- | --- |
| [ChannelMessagesChannel](../api/app/channels/channel_messages_channel.rb) | Channel must be visible to the authenticated user |
| [DirectMessagesChannel](../api/app/channels/direct_messages_channel.rb) | Conversation must be visible to the authenticated user |
| [UserMessagesChannel](../api/app/channels/user_messages_channel.rb) | Personal stream. Typing delegates destination validation to `MessageTypingBroadcastService` |
| [PresenceChannel](../api/app/channels/presence_channel.rb) | Rechecks staff role. Instructors subscribe to assigned cohorts, admins to the shared admin stream |

## External providers and connected systems

One row represents one external service or protocol integration. Meeting and
document links are stored URLs rather than authenticated provider connections.
This inventory covers the running application code and checked-in deployment
configuration. It includes CSG-specific data imports where operators can run
them and excludes sample content and third-party links inside course material.

| Provider or system | Connection and current boundary | CSG or Guam coupling |
| --- | --- | --- |
| Clerk | API verifies JWTs and finds identity by issuer + subject. Web and Expo use Clerk SDKs. Invitations, user lookup and web handoffs use Clerk Backend API. Issuer and verified-email fallback reach platform users. [ClerkAuthenticatable](../api/app/controllers/concerns/clerk_authenticatable.rb) · [ClerkEnvironment](../api/app/services/clerk_environment.rb) | Clerk keys and issuers are deployment-wide. Invite and handoff origins resolve through shared frontend configuration |
| Google sign-in | OAuth delegated to Clerk. [Mobile sign-in](../mobile/src/app/(auth)/sign-in.tsx#L131) | Configured under the app's Clerk instances |
| Resend | Shared deployment key, sender and recipient-specific sends. [Initializer](../api/config/initializers/resend.rb) · [NotificationEmailService](../api/app/services/notification_email_service.rb) | CSG name/support defaults, `csg_learn` tags, shared sender and URLs |
| Amazon S3 | One bucket/client, direct presigned uploads/downloads and deferred deletes. [S3Service](../api/app/services/s3_service.rb) | Bucket from env, runbook names `csg-learning-platform` in `ap-southeast-2`. Prefixes encode entities or upload namespaces without a school key |
| GitHub | App installation/webhook, OAuth identity, checks, grading, issue automation, legacy org access. [GithubAppCredentials](../api/app/services/github_app_credentials.rb) · [GithubWebhookReceiver](../api/app/services/github_webhook_receiver.rb) · [GithubOrganizationAccessService](../api/app/services/github_organization_access_service.rb) | App credentials deployment-wide. Alumni cohorts default to the CSG alumni organization. Other org names are cohort data. Dated tooling contains CSG URLs and issue dedupe marker uses `csg-delivery` |
| Stripe | Restricted API key, signed webhook, cohort price and user purchase. [CourseCheckout](../api/app/services/course_checkout.rb) · [CourseCheckoutWebhooksController](../api/app/controllers/api/v1/course_checkout_webhooks_controller.rb) | One provider account configuration and webhook secret. Checkout-attempt key starts `csg-course-` |
| Vimeo | Direct player embeds from lesson or recording URL. [Web video URLs](../web/src/lib/videoUrls.ts) · [Mobile media source](../mobile/src/lib/media-source.ts) | Per-content provider URL. Mobile wrapper uses a CSG-named CSP nonce |
| YouTube | Embed/playback by video ID, privacy-enhanced embed origin where configured. [Mobile media source](../mobile/src/lib/media-source.ts) · [Web netlify headers](../netlify.toml) | Per-content URL. Same mobile wrapper namespace |
| Loom | Direct embed by recording URL. [Mobile media source](../mobile/src/lib/media-source.ts) | Per-content URL. Same mobile wrapper namespace |
| OpenAI | Optional audio transcription, server-side key and project for the deployment. [OpenaiVoiceProvider](../api/app/services/openai_voice_provider.rb) | Transcription vocabulary includes Guam. Multipart boundary starts `csg-` |
| Expo / EAS | Expo push and receipt APIs, build/update project, native notifications. [ExpoPushNotificationService](../api/app/services/expo_push_notification_service.rb) · [ExpoPushReceiptService](../api/app/services/expo_push_receipt_service.rb) · [app.json](../mobile/app.json) | Fixed CSG app identity, native assets and permissions, OTA project and dev deep links |
| Google Firebase / FCM | Android push transport through Expo. [app.json](../mobile/app.json#L49) · [google-services.json](../mobile/google-services.json) | Firebase app configured for the CSG Android package |
| Apple APNs / App Store | iOS delivery through Expo and Apple app registration. [app.json](../mobile/app.json#L22) · [eas.json](../mobile/eas.json) | Fixed Apple team, CSG bundle ID and universal-link domain |
| Google Play | Android build and submission identity. [app.json](../mobile/app.json#L40) · [eas.json](../mobile/eas.json) | Fixed CSG package and release configuration |
| Web Push / VAPID | Browser-provided endpoints, shared VAPID credentials and subject. [WebPushNotificationService](../api/app/services/web_push_notification_service.rb) · [Service worker](../web/brand-public/sw.js) | CSG PWA cache and fallback notification tag |
| PostHog | Configured client projects capture web/mobile analytics and diagnostics. [Web client](../web/src/lib/posthogClient.ts) · [Mobile client](../mobile/src/lib/analytics.ts) | Keys/hosts are deployment or build config. Identity and events have no school partition documented here |
| Render | Rails/Puma, health checks, scheduled tick. [Deployment runbook](DEPLOYMENT.md#backend--render) · [Health monitor](../.github/workflows/production-health.yml) | Singapore deployment, fixed CSG health-monitor URLs |
| Netlify | Web build, routing, public headers and assets. [netlify.toml](../netlify.toml) · [Brand build](../web/brand-build.ts) | CSG default legacy/canonical domain, web logos, SEO/PWA files and app associations |
| Neon / PostgreSQL | Shared Rails DB and transaction pooler; direct migration connection as configured. [database.yml](../api/config/database.yml) · [Deployment runbook](DEPLOYMENT.md#database--neon) | Deployment DB config, no school ownership built into connection selection |
| Cloudflare | Known proxy ranges and frontend host in forwarding policy. [ProductionTransport](../api/lib/production_transport.rb) · [Deployment runbook](DEPLOYMENT.md) | Domain/DNS deployment config |
| Redis-compatible Action Cable | Optional adapter configured by URL. The runbook describes the inline deployment using async Cable. [Cable adapter initializer](../api/config/initializers/action_cable_adapter.rb) · [cable.yml](../api/config/cable.yml) | Production channel prefix fixed to `csg_learning_platform_production` |
| Hafa Code | Web/mobile append lesson context to external starter URLs. [Web starter links](../web/src/lib/hafaStarterLinks.ts) · [Mobile starter links](../mobile/src/lib/hafa-starter-links.ts) | The checked-in integration contract documents a CSG-only return origin on the Hafa Code side |

There are 22 provider or connected-system rows. Anthropic is absent from the
runtime provider paths reviewed. Zoom, Google Meet and Google Docs are examples
of stored meeting or resource links. They have no separate server-side API
credentials in this checkout.

### Fixed CSG and Guam values

The count is by source group below. Repeated literals and related settings for
one surface share a row. Defaults with environment overrides still matter
because the configuration resolves once per API process, build or client
session. Stable protocol identifiers have compatibility implications during
any rename.

| Source | Fixed value or default |
| --- | --- |
| [API brand](../api/lib/school_brand.rb#L6) | Code School of Guam, CSG Learn, CSG, Code School, CSG support mailbox, CSG school and app URLs |
| [API school clock](../api/lib/school_time.rb#L3) | `Pacific/Guam`, Guam and `ChST` |
| [Cohort release communications](../api/app/services/cohort_release_communications.rb#L100) | Guam-specific unlock-digest time-zone wording |
| [Learner nudges](../api/app/services/learner_nudges.rb#L399) | `Pacific/Guam` branch and “Guam time” |
| [Notification email](../api/app/services/notification_email_service.rb#L58) · [Invite email](../api/app/services/user_invite_email_service.rb#L13) · [Email provenance](../api/app/models/concerns/provider_email_provenance.rb#L5) | Resend application tag `csg_learn` |
| [Agent posting token](../api/app/models/agent_posting_token.rb#L6) | `csg_ap_` prefix, scoped allowlist (`read`, `messages:write`, `grading:write`), and school-pinned `authorize_school_request!` boundary (`test/integration/agent_cli_access_test.rb`) |
| [Home Base token](../api/app/models/home_base_token.rb#L5) | `csg_hb_` prefix and validation |
| [Action Cable config](../api/config/cable.yml#L17) | `csg_learning_platform_production` stream prefix |
| [Stripe checkout](../api/app/services/course_checkout.rb#L205) | `csg-course-` attempt key prefix |
| [GitHub issue delivery](../api/app/models/github_issue_delivery.rb#L34) | `csg-delivery:` marker |
| [OpenAI voice provider](../api/app/services/openai_voice_provider.rb#L8) | Guam in the transcription vocabulary and a `csg-` multipart boundary prefix |
| [Alumni GitHub default](../api/app/models/cohort.rb#L12) | `Code-School-of-Guam-Alumni` for alumni cohorts without a configured organization |
| [Office hours](../api/db/schema.rb#L1272) · [Private meeting configs](../api/db/schema.rb#L1338) | Both `timezone` columns default to `Pacific/Guam` |
| [S3 deployment runbook](DEPLOYMENT.md#environment-variables-render-dashboard) | Bucket documented as `csg-learning-platform` |
| [Production health workflow](../.github/workflows/production-health.yml#L36) · [Health script](../scripts/production-health-check.mjs#L1) | `csg-learn-api.onrender.com` URLs |
| [Web brand](../web/src/lib/brand.ts#L19) | CSG names, mailbox, canonical and legacy URLs, `/CSG-Logo.png`, Guam SEO keywords and area served |
| [Web school clock](../web/src/lib/schoolTime.ts) | `Pacific/Guam`, Guam time, `ChST` and fixed Guam offset |
| [Web brand build](../web/brand-build.ts) · [Public asset templates](../web/brand-public) | CSG logo/mark and generated public identity, canonical links and PWA artifacts |
| [Web service worker](../web/brand-public/sw.js#L1) | CSG cache keys and `csg-learning-update` push tag |
| [Web routing helpers](../web/src/lib/routes.ts#L207) | Synthetic `https://csg.local` base for parsing internal paths |
| [Mobile brand](../mobile/src/lib/brand.ts#L18) | CSG school/product names, support mailbox and web URLs |
| [Mobile school clock](../mobile/src/lib/school-time.ts) | `Pacific/Guam`, Guam time, `ChST` and fixed Guam offset |
| [Mobile build](../mobile/app.json) · [Native brand assets](../mobile/assets/brand) | CSG app names, Expo project, icons, splash, notification assets, permission strings and app IDs |
| [Mobile incoming links](../mobile/src/lib/incoming-link.ts#L14) · [Native intent](../mobile/src/app/+native-intent.tsx#L6) | `csglearn:`, `csgconnect:` and `exp+csg-connect:` protocols |
| [Mobile player wrapper](../mobile/src/lib/media-source.ts#L100) | `csg-player` wrapper nonce |
| [Firebase config](../mobile/google-services.json) | CSG Android package and Firebase project |
| [Hafa Code contract](../web/src/lib/hafaStarterLinks.ts#L1) | Documented CSG-only accepted Learn return origin |
| [Curriculum import](../api/lib/tasks/curriculum.rake#L20) · [Cohort import](../api/lib/tasks/import_cohort_data.rake#L46) | `CSG Full-Stack Bootcamp 2026` and CSG prework-grader import |
| [Prework archive importer](../api/app/services/prework_grader_archive_importer.rb#L88) | `csg_prework_grader_cohort_archive` format |
| [Dated curriculum repair](../api/app/services/curriculum_repair_20261119.rb#L10) | CSG cohort/curriculum IDs, CSG GitHub organizations and hand-edited CSG wording |
| [Dated submission audit](../api/lib/ops/apply_submission_audit_20261118.rb#L5) | `CSG Alumni Learning Library` |
| [Web message drafts](../web/src/lib/messageComposerState.ts#L81) · [Web submission drafts](../web/src/lib/submissionDrafts.ts#L13) · [Mobile search history](../mobile/src/lib/search-history.ts#L25) | CSG-prefixed local state identifiers, keyed by user or record for the current single-school client |
