Rails.application.routes.draw do
  mount ActionCable.server => "/cable"

  get "up" => "rails/health#show", as: :rails_health_check
  get "health", to: "health#show", as: :health_check

  namespace :api do
    namespace :v1 do
      resources :submission_audits, only: [ :index, :update ]
      get "search", to: "search#index"
      resource :feature_settings, only: [ :show, :update ]
      get "feature_settings/changes", to: "feature_settings#changes"
      get "cohorts/:cohort_id/feature_settings", to: "feature_settings#show"
      patch "cohorts/:cohort_id/feature_settings", to: "feature_settings#update"
      get "cohorts/:cohort_id/feature_settings/changes", to: "feature_settings#changes"
      get "learning_skip_dates", to: "learning_skip_dates#index"
      post "learning_skip_dates/preview", to: "learning_skip_dates#preview"
      patch "learning_skip_dates", to: "learning_skip_dates#update"
      get "school_audit_events", to: "school_audit_events#index"
      resource :school_identity, only: :show
      resources :schools, only: [ :index, :show, :update ] do
        post :observer_invitations, on: :member
      end
      get "my_schools", to: "my_schools#index"
      get "school_sending", to: "school_sending#show"
      post "school_sending/release", to: "school_sending#release"
      get "cohort_email_settings", to: "cohort_email_settings#show"
      patch "cohort_email_settings", to: "cohort_email_settings#update"
      resources :cohort_email_templates, only: [ :index, :create ] do
        post :archive, on: :member
      end
      get "ready", to: "/readiness#show", as: :readiness_check
      get "maintenance", to: "maintenance#show"

      namespace :home_base do
        resource :digest, only: :show, controller: :digests
      end

      namespace :ai_foundation do
        resources :approvals, only: [ :index, :create ] do
          post :revoke, on: :member
        end
        resources :budgets, only: [ :index ]
        put "budgets/:feature_key", to: "budgets#update", as: :budget
        resources :reconciliations, only: [ :create ]
        resources :operator_purges, only: [ :create ]
        resources :exclusions, only: [ :index, :create, :destroy ]
        resources :audit_events, only: [ :index ]
        resource :usage_summary, only: [ :show ], controller: :usage_summary
        resource :grading_exercise_config, only: [ :show, :update ], controller: :grading_exercise_config
        resources :grading_audit_events, only: [ :index ], controller: :grading_audit_events
      end

      namespace :study_helper do
        resources :test_cohorts, only: [ :index ]
        put "test_cohorts/:cohort_id", to: "test_cohorts#update", as: :test_cohort
      end

      namespace :study_helper do
        put "readiness/:user_id", to: "readiness#update", as: :readiness
        delete "readiness/:user_id", to: "readiness#destroy"
      end

      # The hint helper panel for learners
      namespace :study_helper do
        get "panel", to: "panel#show", as: :panel
        resources :disclosure_acks, only: [ :create ]
        resources :turns, only: [ :create, :show ], param: :client_request_id
        resources :threads, only: [ :show ]
        post "ask_leon", to: "ask_leon#create", as: :ask_leon
      end

      # Staff: a learner's hint ladder per exercise in a cohort, and its reset
      namespace :study_helper do
        get "ladders", to: "ladders#index", as: :ladders
        post "ladder_resets", to: "ladders#reset", as: :ladder_resets
      end

      # Staff: a cohort's hint helper conversations, one conversation and its
      # transcript, and a help request's linked one; the platform owner: the
      # conversation behind an alert
      namespace :study_helper do
        resources :conversations, only: [ :index, :show ] do
          member { get :transcript }
        end
        get "alert_conversations/:flag_id", to: "alert_conversations#show", as: :alert_conversation
        get "alert_conversations/:flag_id/transcript", to: "alert_conversations#transcript", as: :alert_conversation_transcript
        resources :help_request_links, only: [ :show ] do
          member { get :transcript }
        end
        resources :dm_cards, only: [ :show ] do
          member { get :transcript }
        end
      end

      # The platform owner: the weekly review of conversations at every school
      namespace :study_helper do
        get "review", to: "weekly_review#show", as: :review
        get "review/usage", to: "weekly_review#usage", as: :review_usage
        post "review/sample", to: "weekly_review#sample", as: :review_sample
        get "review/problems", to: "weekly_review#problems", as: :review_problems
        put "review/marks/:id", to: "weekly_review#mark", as: :review_mark
        get "review/marks/:id/conversation", to: "weekly_review#conversation", as: :review_mark_conversation
        get "review/marks/:id/transcript", to: "weekly_review#transcript", as: :review_mark_transcript
        post "review/marks/:id/eval_case", to: "weekly_review#eval_case", as: :review_mark_eval_case
      end

      namespace :public do
        resources :ai_disclosures, only: [ :index ]
      end

      # Assistant posting credentials (isolated from Clerk; see AgentPostingToken)
      namespace :agent do
        resources :messages, only: :create
      end

      # Study helper gate records and block checks (owner-only)
      namespace :study_helper do
        scope "curricula/:curriculum_id", as: :curriculum do
          resources :gate_records, only: [ :index, :create, :destroy ]
          resources :block_checks, only: [ :index, :create ]
        end
      end
      resources :agent_posting_tokens, only: [ :index, :create ] do
        member { patch :revoke }
      end

      # Auth
      get "session", to: "sessions#show"
      post "sessions", to: "sessions#create"
      get "course_offerings/:slug", to: "course_offerings#show"
      get "course_offerings", to: "course_offerings#index"
      post "course_checkouts/accept_guidelines", to: "course_checkouts#accept_guidelines"
      get "course_checkouts", to: "course_checkouts#index"
      get "course_checkouts/:id/receipt", to: "course_checkouts#receipt"
      get "course_checkouts/:id/status", to: "course_checkouts#status"
      post "course_checkouts", to: "course_checkouts#create"
      post "course_payment_events/:id/check", to: "course_payment_events#check"
      post "course_payment_events/:id/resolve", to: "course_payment_events#resolve"
      post "course_checkout_webhooks", to: "course_checkout_webhooks#create"
      resources :activity_events, only: :index
      post "presence", to: "presence#create"
      post "web_handoffs", to: "web_handoffs#create"

      # Profile (current user)
      get "profile", to: "profile#show"
      patch "profile", to: "profile#update"
      resource :learner_work_export, only: %i[show create]
      resource :community_policy, only: :show do
        post :accept
      end
      resource :observer_acknowledgement, only: :show do
        post :accept
      end
      resources :user_blocks, only: [ :index, :create, :destroy ], param: :blocked_user_id
      resources :content_reports, only: [ :index, :show, :create, :update ]
      # Admin-only, read-only: every block between two people (L-3.5).
      get "safety/user_blocks", to: "safety_user_blocks#index", as: :safety_user_blocks
      # Admin-only staff person record (L-3.6).
      resources :team_members, only: :show
      resources :data_deletion_requests, only: [ :index, :show, :create, :update ]

      # Dashboard / student hubs
      patch "dashboard/start_here", to: "dashboard#dismiss_start_here"
      get "dashboard", to: "dashboard#show"
      resources :private_meetings, only: [ :index, :create, :update, :destroy ]
      get "staff/private_meetings", to: "staff_private_meetings#index"
      patch "staff/private_meetings/:id", to: "staff_private_meetings#update"
      post "staff/private_meeting_configs", to: "staff_private_meeting_configs#create"
      post "staff/private_meeting_slots", to: "staff_private_meeting_slots#create"
      delete "staff/private_meeting_slots/:id", to: "staff_private_meeting_slots#destroy"
      get "weekly_plan", to: "weekly_plans#show"
      get "course_outline", to: "course_outlines#show"
      get "my_work", to: "my_works#show"
      get "me/attendance", to: "attendance#me"
      get "observer/cohorts/:cohort_id/attendance/summary", to: "attendance#observer_summary"
      get "observer/cohorts/:cohort_id/attendance/learners/:enrollment_id", to: "attendance#observer_learner"
      get "observer/attendance/notifications", to: "attendance#observer_notifications"
      scope "cohorts/:cohort_id/attendance", controller: :attendance do
        get :summary
        get :schedule
        get "learners/:enrollment_id", action: :learner
        get "sessions/:office_hour_id/:occurrence", action: :session, format: false, constraints: { occurrence: /[^\/]+/ }
        put "sessions/:office_hour_id/:occurrence", action: :update_session, format: false, constraints: { occurrence: /[^\/]+/ }
      end
      get "support_queue", to: "support_queue#show"
      get "recordings", to: "student_recordings#index"
      get "resources", to: "resources#index"

      # Communication / notifications
      resources :announcements, only: [ :index, :show, :create, :update, :destroy ]
      post "cable_token", to: "cable_tokens#create"
      resources :notifications, only: [ :index ] do
        member do
          patch :read, to: "notifications#mark_read"
        end
        collection do
          patch :mark_all_read
        end
      end
      resources :help_requests, only: [ :index, :show, :create, :update ] do
        resources :replies, only: :create, controller: "help_request_replies"
      end
      resources :interventions, only: [ :index, :show, :create, :update ] do
        resources :notes, only: :create, controller: "intervention_notes"
      end
      resources :recovery_plans, only: [ :index, :show, :create, :update ] do
        resources :check_ins, only: :create, controller: "recovery_plan_check_ins"
      end
      get "push_subscriptions/config", to: "push_subscriptions#configuration"
      patch "push_subscriptions/preferences", to: "push_subscriptions#update_preferences"
      patch "push_subscriptions/web_preferences", to: "push_subscriptions#update_web_preferences"
      post "push_subscriptions", to: "push_subscriptions#create"
      delete "push_subscriptions", to: "push_subscriptions#destroy"
      post "mobile_push_tokens", to: "mobile_push_tokens#create"
      delete "mobile_push_tokens", to: "mobile_push_tokens#destroy"
      get "mobile_push_tokens/config", to: "mobile_push_tokens#show_config"
      patch "mobile_push_tokens/preferences", to: "mobile_push_tokens#update_preferences"
      post "message_attachments/presign", to: "message_attachments#presign"
      post "transcriptions", to: "transcriptions#create"
      patch "message_preferences", to: "message_preferences#update"
      patch "time_zone_preferences", to: "time_zone_preferences#update"
      patch "editor_preferences", to: "editor_preferences#update"
      get "cohort_email_preference", to: "cohort_email_preferences#show"
      patch "cohort_email_preference", to: "cohort_email_preferences#update"
      get "nudge_preferences", to: "nudge_preferences#show"
      patch "nudge_preferences", to: "nudge_preferences#update"
      get "messages/search", to: "messages_search#index"
      # Peek cards (L-0.5)
      get "records/:type/:id/summary", to: "record_summaries#show", as: :record_summary
      get "records/:type/:id/related", to: "record_summaries#related", as: :record_related
      get "records/:type/:id/usage", to: "record_summaries#usage", as: :record_usage
      get "records/:type/:id/detail", to: "record_summaries#detail", as: :record_detail
      resources :workspaces, only: [ :index, :show, :create, :update ] do
        resources :memberships, only: [ :create, :destroy ], controller: "workspace_memberships"
      end
      resources :channels, only: [ :index, :show, :create, :update, :destroy ] do
        member do
          patch :read, to: "channels#mark_read"
        end
        resources :messages, only: [ :create ]
      end
      resources :direct_conversations, only: [ :index, :show, :create ] do
        collection do
          get :available_users
        end
        member do
          patch :read, to: "direct_conversations#mark_read"
        end
      end
      post "direct_conversations/:direct_conversation_id/messages", to: "messages#create_direct"
      resources :messages, only: [ :update, :destroy ] do
        member do
          get :destination
          get :thread
          patch :pin
          delete :pin, action: :unpin
          post :reactions, action: :react
          delete :reactions, action: :unreact
        end
      end

      # Watch progress (student updates their own)
      patch "watch_progress", to: "watch_progresses#update"
      get "watch_progress/student/:user_id", to: "watch_progresses#student_progress"
      get "watch_progress/student/:user_id/lesson_videos", to: "watch_progresses#student_lesson_video_progress"

      # Users (admin)
      resources :users, only: [ :index, :show, :create, :update, :destroy ] do
        member do
          post :resend_invite
          patch :unarchive
        end
      end

      post "course_packages/preview", to: "course_packages#preview"
      resources :course_packages, only: [ :create ]

      post "curricula/:id/clone", to: "authoring_clones#create", defaults: { kind: "curriculum" }
      post "modules/:id/clone", to: "authoring_clones#create", defaults: { kind: "module" }
      post "cohorts/:id/clone", to: "authoring_clones#create", defaults: { kind: "cohort" }
      post "class_templates/:id/cohorts", to: "authoring_clones#create", defaults: { kind: "class_template" }
      resources :class_templates, only: [ :index, :create, :update, :destroy ]

      # Curricula with nested modules
      resources :curricula, only: [ :index, :show, :create, :update, :destroy ] do
        resources :resources, only: [ :index, :create, :destroy ], controller: "curriculum_resources" do
          member do
            post :complete
            post :download
          end
        end
        # Template files every new cohort on the curriculum starts with
        resources :files, only: [ :index, :create, :update, :destroy ], controller: "curriculum_files" do
          collection do
            post :links, action: :create_link
            post :docs, action: :create_doc
          end
          member do
            post :complete
            get :doc
            get :download
            get :preview
          end
        end
        post "modules/reorder", to: "modules#reorder"
        resources :modules, only: [ :index, :create ]
        # Bulk "Optional extra" for lesson videos: GET previews, POST applies
        resource :optional_extras, only: [ :show, :create ]
      end
      resources :learning_objectives, only: [ :index, :create, :update, :destroy ]
      resources :rubrics, only: [ :index, :create, :update, :destroy ]
      resources :feedback_snippets, only: [ :index, :create, :update, :destroy ] do
        member do
          post :use
        end
      end
      resources :knowledge_checks, only: [] do
        resources :attempts, only: :create, controller: "knowledge_check_attempts"
      end

      # Modules (shallow) with nested lessons
      resources :modules, only: [ :show, :update, :destroy ] do
        resources :lessons, only: [ :index, :create ]
        post :exercises, to: "lessons#create_exercise"
      end

      # Lessons (shallow) with nested content blocks
      resources :lessons, only: [ :show, :update, :destroy ] do
        member do
          patch :editor, to: "lessons#update_editor"
          patch :archive
          patch :restore
          post :move
          post :duplicate
        end
        resources :content_blocks, only: [ :index, :create ]
        resource :objective_alignments, only: :update
        resource :block_editor, only: [ :show, :update ], controller: "lesson_block_editors"
      end

      # Generic video presign (staff, no content block needed)
      post "video_presign", to: "content_blocks#generic_video_presign"
      post "video_upload_complete", to: "content_blocks#video_upload_complete"

      # Orphan S3 cleanup: called by the upload UI when a presigned PUT
      # succeeds but the follow-up DB write fails.
      delete "uploads/abandon", to: "uploads#abandon"
      post "uploads/multipart/initiate", to: "uploads#multipart_initiate"
      post "uploads/multipart/part_url", to: "uploads#multipart_part_url"
      post "uploads/multipart/complete", to: "uploads#multipart_complete"
      delete "uploads/multipart/abort", to: "uploads#multipart_abort"

      # Content blocks (shallow) with video endpoints
      resources :content_blocks, only: [ :show, :update, :destroy ] do
        resource :check_policy, only: [ :show, :update, :destroy ], controller: "exercise_check_policies"
        member do
          post :video_presign
          get :video_stream
          patch :video_progress
          patch :study_helper_final_project
          patch :course_review_work
        end
      end

      post "github_identity/callback", to: "github_identities#callback"
      post "enrollments/:enrollment_id/github_identity/prepare", to: "github_identities#prepare"
      post "github_app/setup", to: "github_app_installations#callback"
      post "webhooks/resend", to: ->(env) { ResendMailWebhookEndpoint.new.call(env) }
      post "webhooks/github", to: ->(env) { GithubWebhookEndpoint.new.call(env) }

      # Cohorts with nested enrollments
      resources :cohorts, only: [ :index, :show, :create, :update, :destroy ] do
        resource :calendar_subscription, only: [ :show, :create, :destroy ], format: false, constraints: { cohort_id: /[1-9][0-9]*/ } do
          post :rotate
        end
        collection do
          get :accessible
        end
        post "setup_readiness", on: :member
        post "verify_offering_price", on: :member
        post "enrollments/bulk", to: "enrollments#bulk"
        resources :github_app_installations, only: [ :index, :create ] do
          post :prepare, on: :collection
        end
        resources :enrollments, only: [ :index, :create ]
        resources :instructor_assignments, only: [ :index, :create, :destroy ], controller: "cohort_instructor_assignments" do
          patch :lesson_editing, on: :member
        end
        resource :learning_insights, only: :show, controller: "cohort_learning_insights"
        resource :quiet_window, only: [ :show, :update ], controller: "cohort_quiet_windows"
        resource :release_communications, only: :show, controller: "cohort_release_communications"
        get "email_preview", to: "cohort_email_previews#index"
        post "email_preview", to: "cohort_email_previews#create"
        resource :email_test_send, only: %i[show create], controller: "cohort_email_test_sends"
        get "email_configuration", to: "cohort_email_configurations#show"
        patch "email_configuration", to: "cohort_email_configurations#update"
        get "email_role_assignments", to: "cohort_email_role_assignments#show"
        patch "email_role_assignments", to: "cohort_email_role_assignments#update"
        get "email_timeline", to: "cohort_email_schedules#show"
        get "email_deliveries", to: "cohort_email_deliveries#index"
        post "email_schedule/pause", to: "cohort_email_schedules#pause"
        post "email_schedule/resume", to: "cohort_email_schedules#resume"
        get "email_attention_items", to: "cohort_email_deliveries#attention_items"
        post "email_attention_items/:id/resolve", to: "cohort_email_deliveries#resolve_attention"
        post "email_schedule/approve", to: "cohort_email_schedules#approve"
        patch "email_schedule/template", to: "cohort_email_schedules#adopt_template"
        post "email_schedule/manual_sends", to: "cohort_email_schedules#confirm_manual"
        get "email_one_offs", to: "cohort_email_one_offs#index"
        post "email_one_offs/preview", to: "cohort_email_one_offs#preview"
        post "email_one_offs", to: "cohort_email_one_offs#create"
        post "email_one_offs/:id/confirm", to: "cohort_email_one_offs#reconfirm"
        get "update_email", to: "cohort_update_emails#show"
        post "update_email/preview", to: "cohort_update_emails#preview"
        # "Make a copy for this cohort": GET previews, POST copies.
        resource :curriculum_copy, only: [ :show, :create ], controller: "curriculum_copies"
        member do
          get :home
          get :student_view
          get :github_access
          get :github_sync_health
          patch :module_access
          patch :announcements
          patch :class_resources
        end
        # Cohort-scoped grading and GitHub sync per module
        get "grade_progress", to: "cohort_grading#export_csv", defaults: { format: :csv }
        get "modules/:module_id/submissions", to: "cohort_grading#index", as: :module_submissions
        post "modules/:module_id/sync_github", to: "cohort_grading#sync_all", as: :module_sync_github
        post "modules/:module_id/sync_github/:user_id", to: "cohort_grading#sync_student", as: :module_sync_student
        patch "modules/:module_id/submission_windows", to: "cohort_module_submission_windows#update", as: :module_submission_windows

        resources :office_hours, only: [ :index, :create, :update, :destroy ]
        get "setup_checklist", to: "cohort_setup_checklists#show"
        patch "setup_checklist", to: "cohort_setup_checklists#update"
        get "schedule_setup", to: "cohort_schedule_setup#show"
        post "schedule_setup/sessions/:id/activate", to: "cohort_schedule_setup#activate_session"
        delete "schedule_setup/sessions/:id", to: "cohort_schedule_setup#destroy_session"

        # Shared class files and per-student private folders (S3-backed)
        resources :files, only: [ :index, :create, :update, :destroy ], controller: "cohort_files" do
          collection do
            patch :rename_folder
            post :import_curriculum
            post :copy_from_cohort
            get :export_zip
          end
          member do
            post :complete
            get :download
            get :preview
            post :copy_to_students
            get :versions
            post :versions, action: :create_version
            post "versions/:version_id/complete", action: :complete_version, as: :complete_version
            get :doc
            patch :doc, action: :update_doc
            get :revisions
            get "revisions/:revision_id", action: :revision, as: :revision
            post "revisions/:revision_id/restore", action: :restore_revision, as: :restore_revision
            patch :review
            get :comments
            post :comments, action: :create_comment
            delete "comments/:comment_id", action: :destroy_comment, as: :comment
          end
        end

        # S3-backed recordings
        resources :recordings, only: [ :index, :show, :create, :update, :destroy ] do
          resource :sharing, only: [ :show, :update ], controller: :recording_shares do
            post :play
          end
          get :lesson_options, on: :collection
          member do
            get :stream_url
          end
        end
        post "recordings_presign", to: "recordings#presign"
        patch "recordings_reorder", to: "recordings#reorder"
        get "watch_progress", to: "watch_progresses#cohort_progress"
        get "lesson_video_progress", to: "watch_progresses#cohort_lesson_video_progress"
      end

      # Enrollments with access overrides
      get "certificates/:code", to: "certificates#show"
      post "public_recording/resolve", to: "public_recordings#resolve"
      post "public_recording/play", to: "public_recordings#play"
      get "public_recording/media", to: "public_recordings#media"
      get "calendar/feed.ics", to: "calendar_feeds#show", format: false
      resource :calendar_subscription, only: [ :show, :create, :destroy ], format: false do
        post :rotate
      end
      resources :enrollments, only: [ :show, :update, :destroy ] do
        resource :certificate, only: [ :show, :update ], controller: "enrollment_certificates" do
          post :revoke
          post :reissue
        end
        resources :github_repository_bindings, only: [ :index, :create ] do
          post :verify, on: :member
        end
        resource :learning_plan, only: [ :show, :update ]
        resources :extensions, only: [ :index, :create, :update, :destroy ], controller: "learner_extensions"
        resources :nudges, only: :index, controller: "learner_nudges"
        resource :pace, only: [ :show, :update ], controller: "personal_paces"
        resources :module_assignments, only: [ :index, :create ]
        resources :lesson_assignments, only: [ :index, :create ]
        resource :restart, only: :create, controller: "enrollment_restarts"
      end

      # Access overrides (shallow)
      resources :module_assignments, only: [ :show, :update, :destroy ]
      resources :lesson_assignments, only: [ :show, :update, :destroy ]

      # Progress
      get "progress", to: "progress#index"
      patch "progress", to: "progress#update"
      get "progress/student/:user_id", to: "progress#student"
      get "progress/student/:user_id/communication", to: "student_communications#show"

      # Submissions
      get "grading_queue", to: "grading_queue#index"
      # Before resources :submissions, so the batch paths aren't read as ids.
      get "submissions/batch_review", to: "submission_batches#show"
      post "submissions/batch_grade", to: "submission_batches#create"
      resources :submissions, only: [ :index, :show, :create, :update ] do
        resource :github_checks, only: [ :show, :create ], controller: "submission_github_checks"
        resource :ai_grading_suggestion, only: [ :show, :create ], controller: "ai_grading/suggestions" do
          post :preview
          post :dismiss
        end
        member do
          patch :grade
          get :github_issue
          post :retry_github_issue
          post :evaluate_grade_suggestion
        end
      end
    end
  end
end
