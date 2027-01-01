// Generated from docs/openapi.json. DO NOT EDIT. Run npm run api:generate in web/.
export interface paths {
    "/api/v1/cohorts/{cohort_id}/recordings/{recording_id}/sharing": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                recording_id: number;
            };
            cookie?: never;
        };
        /** Teaching staff only. Current link and web plays */
        get: {
            parameters: {
                query?: {
                    after?: number;
                };
                header?: never;
                path: {
                    cohort_id: number;
                    recording_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description OK */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingSharing"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Enable, replace or revoke a recording link */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    recording_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        /** @enum {string} */
                        operation: "enable" | "replace" | "revoke";
                        confirmed: boolean;
                        revision: string;
                    };
                };
            };
            responses: {
                /** @description OK */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingSharing"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/recordings/{recording_id}/sharing/play": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                recording_id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Report an authenticated learner play */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    recording_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        /** Format: uuid */
                        play_id: string;
                    };
                };
            };
            responses: {
                /** @description Accepted */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/public_recording/resolve": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Resolve or refresh a guest recording */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        token: string;
                    };
                };
            };
            responses: {
                /** @description OK */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GuestRecording"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/public_recording/play": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Report an anonymous play */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        token: string;
                        session_token: string;
                        /** Format: uuid */
                        play_id: string;
                    };
                };
            };
            responses: {
                /** @description Accepted */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/update_email": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Signer choices, learner count and send window for emailing a cohort Update
         * @description School admins only, while the school's cohort email is on. Writes nothing.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description What the Update's email composer offers */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortUpdateEmailOptions"];
                    };
                };
                /** @description Only a current school admin can email a cohort, and only while cohort email is on */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/update_email/preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Preview the email a cohort Update would send for a sample learner
         * @description Returns the digest the Update's save carries in `cohort_email.preview_digest`. Writes nothing.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortUpdateEmailDraft"];
                };
            };
            responses: {
                /** @description The rendered copy, the learners it would reach now and the confirmation digest */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortUpdateEmailPreview"];
                    };
                };
                /** @description Only a current school admin can email a cohort, and only while cohort email is on */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The title, body, signer or links cannot be emailed */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List eligible recipients for a cohort email template or sequence entry */
        get: {
            parameters: {
                query?: {
                    /** @description Choose exactly one template or sequence entry key. */
                    template_key?: string;
                    /** @description Choose exactly one template or sequence entry key. */
                    entry_key?: string;
                };
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Eligible learners in the selected cohort */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreviewRecipients"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The school or role cannot access cohort email */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort or eligible learner unavailable. Unavailable recipients share the same error and code. */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The template or a field could not be resolved safely */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreviewError"];
                    };
                };
                /** @description Authenticated rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRateLimitError"];
                    };
                };
                /** @description Preview storage is unavailable or the application is under maintenance */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        /** Preview a saved cohort email template or sequence entry for one eligible learner */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailPreviewRequest"];
                };
            };
            responses: {
                /** @description Rendered email subject and body, with substitutions escaped */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreview"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The school or role cannot access cohort email */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort or eligible learner unavailable. Unavailable recipients share the same error and code. */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The template or a field could not be resolved safely */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreviewError"];
                    };
                };
                /** @description Authenticated rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRateLimitError"];
                    };
                };
                /** @description Preview storage is unavailable or the application is under maintenance */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_test_send": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read the signed-in school admin’s verified inbox and test quota */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Verified inbox and remaining test attempts */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTestStatus"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description School admin access or enabled cohort email is required */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort not found in the selected school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The admin or address is ineligible */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreviewError"];
                    };
                };
                /** @description Authenticated rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRateLimitError"];
                    };
                };
                /** @description Test storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Send a labeled cohort email test to the signed-in school admin only
         * @description Renders the base template with fictional learner values. Tests share the school email budget and respect existing holds. Tests do not open a hold or create an approval, scheduled send or learner delivery.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailTestRequest"];
                };
            };
            responses: {
                /** @description Test submitted to the email provider with updated quota */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTestStatus"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description School admin access or enabled cohort email is required */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort not found in the selected school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The admin or address is ineligible, the template cannot be rendered safely, or mail is suppressed, held, or out of budget */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreviewError"];
                    };
                };
                /** @description The test quota or authenticated rate limit was exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTestRateLimitError"];
                    };
                };
                /** @description Delivery could not be confirmed, storage is unavailable, or the application is under maintenance */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_role_assignments": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read cohort email signers and signature previews */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Role mappings, a revision token, signature previews and staff authorized for the cohort */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailRoleAssignments"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The school or role cannot access cohort email */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Authenticated rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRateLimitError"];
                    };
                };
                /** @description Signer storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Update cohort email signers */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailRoleAssignmentsUpdate"];
                };
            };
            responses: {
                /** @description Role mappings, a revision token, signature previews and staff authorized for the cohort */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailRoleAssignments"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The school or role cannot access cohort email */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The signer revision is missing or differs from the latest saved mappings. The error code is stale_resource. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Invalid assignment or unavailable staff member */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Authenticated rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRateLimitError"];
                    };
                };
                /** @description Signer storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_configuration": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read a cohort email draft */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Cohort email configuration and setup feedback */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailConfiguration"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The school or role cannot access cohort email */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Configuration storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Save a cohort email draft */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailConfigurationUpdate"];
                };
            };
            responses: {
                /** @description Cohort email configuration and setup feedback */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailConfiguration"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The school or role cannot access cohort email */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The draft changed after it was opened */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Invalid draft data */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Configuration storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/calendar_subscription": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read the selected school’s learner subscription status */
        get: operations["getLearnerCalendarSubscription"];
        put?: never;
        /** Issue a private deadline link */
        post: operations["issueLearnerCalendarSubscription"];
        /** Revoke the current private deadline link */
        delete: operations["revokeLearnerCalendarSubscription"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/calendar_subscription/rotate": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Replace the current private deadline link */
        post: operations["rotateLearnerCalendarSubscription"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/calendar_subscription": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Read the holder’s teaching calendar subscription status
         * @description Requires a current school admin or an assigned instructor in the selected school. Manages only the signed-in holder’s link.
         */
        get: operations["getTeachingCalendarSubscription"];
        put?: never;
        /**
         * Issue a private teaching calendar link
         * @description Requires a current school admin or an assigned instructor in the selected school. Manages only the signed-in holder’s link.
         */
        post: operations["issueTeachingCalendarSubscription"];
        /**
         * Revoke the private teaching calendar link
         * @description Requires a current school admin or an assigned instructor in the selected school. Manages only the signed-in holder’s link.
         */
        delete: operations["revokeTeachingCalendarSubscription"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/calendar_subscription/rotate": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Replace the private teaching calendar link
         * @description Requires a current school admin or an assigned instructor in the selected school. Manages only the signed-in holder’s link.
         */
        post: operations["rotateTeachingCalendarSubscription"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/calendar/feed.ics": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Get the holder’s private learner calendar */
        get: operations["getPrivateCalendarFeed"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        /** Check the holder’s private learner calendar */
        head: operations["headPrivateCalendarFeed"];
        patch?: never;
        trace?: never;
    };
    "/api/v1/schools/{id}/observer_invitations": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Request an observer invitation as the platform owner */
        post: operations["createPlatformObserverInvitation"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/notifications": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["NotificationsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/notifications/{id}/read": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["NotificationResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/notifications/mark_all_read": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MarkAllNotificationsReadResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/activity_events": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ActivityEventsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/help_requests": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["HelpRequestsResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["HelpRequestResponse"];
                    };
                };
                /** @description Successful response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["HelpRequestResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/help_requests/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["HelpRequestResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["HelpRequestResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/recordings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/recordings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortRecordingsResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CreateRecordingInput"];
                };
            };
            responses: {
                /** @description Successful response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/lessons/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/lessons/{id}/editor": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/lessons/{id}/archive": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/lessons/{id}/restore": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/progress": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ProgressListResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["ProgressUpdateInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ProgressUpdateResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/submissions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionsListResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submissions/batch_review": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Batch review: one exercise's ungraded work (staff)
         * @description Ungraded latest attempts on one exercise in the viewer's scope (the cohort named, or every cohort they may see), with answer text, links, runner config and grade suggestions, so passing work can be approved together. Old module, lesson and block ids from before a cohort's copy resolve to the copy's when cohort_id is given.
         */
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                    /** @description Limit the exercise list to this module. */
                    module_id?: number;
                    /** @description Limit the exercise list to this lesson. */
                    lesson_id?: number;
                    /** @description The exercise to review; defaults to the one with the most waiting. */
                    content_block_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["BatchReviewResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submissions/batch_grade": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Approve several submissions with Pass or B (staff)
         * @description Grades each listed ungraded latest attempt with the same passing grade and optional feedback, exactly as a single grade saves it. Locks curricula (FOR SHARE), then enrollments, then submissions, each in ascending id order, and checks every item under those locks. Items that fail a check are skipped with a reason; 422 when none could be graded.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["BatchGradeInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["BatchGradeResponse"];
                    };
                };
                /** @description Invalid request, or nothing could be graded */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["BatchGrade422Response"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submissions/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/submissions/{id}/grade": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** @description When called with an AgentPostingToken without `read` scope, returns only `{ submission: { id, grade, updated_at } }`. */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["SubmissionGradeInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionGradeResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/submissions/{submission_id}/github_checks": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    submission_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubChecksResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    submission_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubChecksResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submissions/{id}/retry_github_issue": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RetryGithubIssueResponse"];
                    };
                };
                /** @description GitHub feedback delivery is already in progress for this submission; try again in a moment. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submissions/{id}/evaluate_grade_suggestion": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["EvaluateGradeSuggestionResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/content_blocks/{content_block_id}/check_policy": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    content_block_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ExerciseCheckPolicyResponse"];
                    };
                };
            };
        };
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    content_block_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["ExerciseCheckPolicyInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ExerciseCheckPolicyResponse"];
                    };
                };
                /** @description Invalid check rules or unsupported content block type */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiValidationError"];
                    };
                };
            };
        };
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    content_block_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ExerciseCheckPolicyResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/curricula/{curriculum_id}/gate_records": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * List a course's study helper gate records
         * @description Platform owner only, in an active school context. Returns the version set this server runs, whether the course is ready (gate record and protection), the marked final-project block, and the course's gate records, newest first. Cache-Control: private, no-store.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperGateRecordsResponse"];
                    };
                };
                /** @description Not the platform owner, or no active school context */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description No such curriculum (or gate record) in this school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Record a course's study helper gate record
         * @description Platform owner only. Records the version set that passed the launch gate for this course, the gate report (counts and denominators), the approval time and the fixture exercises' fingerprints, audited as study_helper.gate_recorded. Refused (422, code course_not_protected, naming the blocks) while a protected block in a published lesson has no staff solution or the marked final project isn't set to No AI help. The version set must be the one this server runs (version_set_not_running). A fixture whose solution or Stuck? box changed since the run returns 409 fixture_changed; a second record for the same version set returns 409 already_recorded.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperGateRecordInput"];
                };
            };
            responses: {
                /** @description Recorded */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperGateRecordResponse"];
                    };
                };
                /** @description Not the platform owner, or no active school context */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description No such curriculum (or gate record) in this school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description A fixture block changed since the check ran, or the course already has a record for this version set */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperGateRecordRefusal"];
                    };
                };
                /** @description Course protection incomplete, or invalid version set, report, approval time or fixtures */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperGateRecordRefusal"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/curricula/{curriculum_id}/block_checks": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * List a course's study helper block checks
         * @description Platform owner only, in an active school context. Returns the version set this server runs, each Hints on exercise or code challenge in the course's unarchived lessons with its current fingerprint and where it stands under the running version set (passed, not_yet_checked, answer_changed), and the course's most recent 200 block check and gate fixture rows, newest first. Cache-Control: private, no-store.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperBlockChecksResponse"];
                    };
                };
                /** @description Not the platform owner, or no active school context */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description No such curriculum in this school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Record a study helper block check
         * @description Platform owner only. Records one block check of a Hints on exercise with a staff solution: whether it passed under the version set this server runs, the fingerprint it tested and its report (counts and denominators, plus cost or other keys as sent), audited as study_helper.block_check_recorded. A passing check for the block's current fingerprint reopens the helper panel on that block. A failing check is kept and reopens nothing. The version set and fingerprint version must be the ones this server runs. A block whose solution or text from its first details box on changed since the run returns 409 block_changed; a second passing check for the same version set and fingerprint returns 409 already_recorded.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperBlockCheckInput"];
                };
            };
            responses: {
                /** @description Recorded */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperBlockCheckResponse"];
                    };
                };
                /** @description Not the platform owner, or no active school context */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description No such curriculum in this school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The block changed since the check ran, or the same pass is already recorded */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperBlockCheckRefusal"];
                    };
                };
                /** @description Invalid version set, fingerprint, result or report, or the block isn't a Hints on exercise of this course with a staff solution */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperBlockCheckRefusal"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/curricula/{curriculum_id}/gate_records/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /**
         * Remove a course's study helper gate record
         * @description Platform owner only. Removes the record and its fixture rows, audited as study_helper.gate_removed. The course closes under that version set until a new record exists.
         */
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Removed */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not the platform owner, or no active school context */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description No such curriculum (or gate record) in this school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/content_blocks/{id}/study_helper_final_project": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Mark or unmark a block as its course's final project
         * @description Platform owner only. Marking clears any other mark in the course. The lesson's version doesn't advance.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperFinalProjectMarkInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperFinalProjectMarkResponse"];
                    };
                };
                /** @description Not the platform owner */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Not an exercise or code challenge block, or marked isn't a boolean */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiValidationError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/content_blocks/{id}/course_review_work": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Mark, move, or unmark a block as its course's reviewed work
         * @description Staff with lesson editing access. At most one block in a curriculum can carry the mark. Marking a second block returns 409 naming the currently marked block unless move is true. The lesson's version doesn't advance.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CourseReviewWorkMarkInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CourseReviewWorkMarkResponse"];
                    };
                };
                /** @description Staff member cannot edit lessons in this curriculum */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Another block in this curriculum is already marked as the course's reviewed work */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CourseReviewWorkMarkConflict"];
                    };
                };
                /** @description Not an exercise or code challenge block, or marked/move isn't a boolean */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiValidationError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/content_blocks/{id}/video_progress": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["VideoProgressInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["VideoProgressResponse"];
                    };
                };
                /** @description The recording source changed (video_source_changed), or the enrollment changed in flight. Reload the lesson before saving. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        trace?: never;
    };
    "/api/v1/content_blocks/{id}/video_stream": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    /** @description Stable id of an attached video version. Omit to play the first version (or the legacy upload). */
                    version_id?: string;
                };
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["VideoStreamResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/watch_progress": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["WatchProgressInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WatchProgressUpdateResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/recordings/lesson_options": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** @description Active lessons from the cohort curriculum. Teaching staff only. */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingLessonOptionsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/recordings/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["UpdateRecordingInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordingResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/workspaces": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WorkspacesResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WorkspacesResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WorkspaceResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WorkspaceResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/channels": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ChannelsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ChannelsResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ChannelResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ChannelResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/direct_conversations": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                    student_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DirectConversationsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DirectConversationsResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DirectConversationResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DirectConversationResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/direct_conversations/available_users": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AvailableDirectUsersResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AvailableDirectUsersResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/messages/search": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageSearchResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageSearchResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/learner_work_export": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Check for the current learner's work archive
         * @description Uses the selected school and the caller's eligible enrollments. A ready archive has a private signed URL valid for at most five minutes.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Current export status */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerWorkExportStatus"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Request the current learner's work archive
         * @description Queues one export per user and school at a time, subject to a per-user request limit.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Archive request accepted */
                202: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerWorkExportQueued"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/profile": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ProfileResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ProfileResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ProfileUpdateResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ProfileUpdateResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/community_policy": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CommunityPolicyResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CommunityPolicyResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/observer_acknowledgement": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Current student records acknowledgement for the signed-in observer's selected school. */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverAcknowledgementResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/user_blocks": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description BlockedUsersResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["BlockedUsersResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description BlockedUserResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["BlockedUserResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/content_reports": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    /** @description open: pending and reviewing, oldest first. resolved: actioned and dismissed, most recently resolved first. Without it: the 200 most recent reports. */
                    view?: "open" | "resolved";
                    status?: "pending" | "reviewing" | "actioned" | "dismissed";
                    page?: number;
                    per_page?: number;
                    /** @description Only records by or about this person. An id that names nobody lists nothing. */
                    user_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ContentReportsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ContentReportsResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ContentReportResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ContentReportResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/data_deletion_requests": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DataDeletionRequestsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DataDeletionRequestsResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DataDeletionRequestResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DataDeletionRequestResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/push_subscriptions/config": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description PushConfigResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PushConfigResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/mobile_push_tokens/config": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MobilePushConfig */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MobilePushConfig"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohort_email_settings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read cohort email settings for the selected active school */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Cohort email settings */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailSettings"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Change cohort email settings for the selected active school */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailSettingsUpdate"];
                };
            };
            responses: {
                /** @description Saved cohort email settings */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailSettings"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohort_email_templates": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List email templates in the selected school or cohort */
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                    history?: boolean;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Templates and school authoring options */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTemplateLibrary"];
                    };
                };
            };
        };
        put?: never;
        /** Save or validate a new email template version */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailTemplateCreateRequest"];
                };
            };
            responses: {
                /** @description Structural and content feedback, including non-blocking warnings, without saving */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTemplateValidation"];
                    };
                };
                /** @description Created template version */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTemplateVersion"];
                    };
                };
                /** @description The base version is missing or differs from the latest saved version for this template. The error code is stale_resource. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohort_email_templates/{id}/archive": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Archive the latest template version */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Archived template version */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTemplateVersion"];
                    };
                };
                /** @description The requested version is older than the latest version in the same template scope. The error code is stale_resource. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/feature_settings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description FeatureSettingsData */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["FeatureSettingsData"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description FeatureSettingsData */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["FeatureSettingsData"];
                    };
                };
                /** @description Turning calendar_subscriptions back on while private calendar links are paused, without paused_calendar_links set to restore or revoke. Nothing is saved. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PausedCalendarLinksChoiceRequiredError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/feature_settings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description FeatureSettingsData */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["FeatureSettingsData"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description FeatureSettingsData */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["FeatureSettingsData"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/sessions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SessionResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SessionResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/community_policy/accept": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CommunityPolicyResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CommunityPolicyResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/observer_acknowledgement/accept": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        /** @constant */
                        accepted: true;
                        version: string;
                    };
                };
            };
            responses: {
                /** @description Student records acknowledgement with the original acceptance time for an already accepted version. */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverAcknowledgementResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cable_token": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CableTokenResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CableTokenResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/message_preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessagePreferenceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessagePreferenceResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/message_attachments/presign": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageAttachmentPresignResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageAttachmentPresignResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/push_subscriptions/preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageNotificationPreferenceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageNotificationPreferenceResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/push_subscriptions/web_preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WebPushNotificationPreferenceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WebPushNotificationPreferenceResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/mobile_push_tokens/preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MobilePushConfig */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MobilePushConfig"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/mobile_push_tokens": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MobilePushTokenResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MobilePushTokenResponse"];
                    };
                };
                /** @description MobilePushTokenResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MobilePushTokenResponse"];
                    };
                };
            };
        };
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/push_subscriptions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description No content */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/user_blocks/{blocked_user_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    blocked_user_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/content_reports/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ContentReportResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ContentReportResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ContentReportResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ContentReportResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/data_deletion_requests/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DataDeletionRequestResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DataDeletionRequestResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DataDeletionRequestResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DataDeletionRequestResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/workspaces/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WorkspaceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WorkspaceResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WorkspaceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WorkspaceResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/channels/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ChannelResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ChannelShowResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ChannelResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ChannelResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ChannelResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ChannelResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/direct_conversations/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DirectConversationResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DirectConversationShowResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/workspaces/{id}/memberships": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WorkspaceResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WorkspaceResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/workspaces/{id}/memberships/{user_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                    user_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description WorkspaceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WorkspaceResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/channels/{id}/read": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ChannelResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ChannelResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/direct_conversations/{id}/read": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description DirectConversationResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["DirectConversationResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/channels/{channel_id}/messages": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    channel_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
                /** @description MessageResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
                /** @description MessageResponse */
                202: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/direct_conversations/{direct_conversation_id}/messages": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    direct_conversation_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
                /** @description MessageResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
                /** @description MessageResponse */
                202: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/messages/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
                /** @description MessageResponse */
                202: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/messages/{id}/pin": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/messages/{id}/reactions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/messages/{id}/thread": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description ThreadResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ThreadResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/messages/{id}/destination": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MessageDestination */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MessageDestination"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/agent_posting_tokens": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AgentPostingTokensResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AgentPostingTokensResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AgentPostingTokenCreatedResponse */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AgentPostingTokenCreatedResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/agent_posting_tokens/{id}/revoke": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AgentPostingTokenResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AgentPostingTokenResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/school_sending": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** The selected school's send hold, daily budget use, this hour's delivery failures and recent alerts (staff) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SchoolSendingResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolSendingResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/school_sending/release": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Release the selected school's active send hold, named by hold_id (school admin) */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SchoolSendingResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolSendingResponse"];
                    };
                };
                /** @description The named hold is no longer the school's active hold; the body carries the current state */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolSendingConflict"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/lessons/{lesson_id}/block_editor": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read a lesson for the block editor (staff; saving needs lesson editing access) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    lesson_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonBlockEditorResponse"];
                    };
                };
            };
        };
        /**
         * Save every block of a lesson in one transaction (staff; saving needs lesson editing access)
         * @description Atomic: lesson settings, blocks in order, removals and objective alignments commit together. Block ids are kept on reorder. 409 with code stale_editor when base_updated_at is not the current version; 422 with code learner_data, confirm_watch_reset or blocks_mismatch when a save would lose learner work or doesn't list every block, or retry when it collided with learner writes and saved nothing.
         */
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    lesson_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["LessonBlockEditorInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonBlockEditorResponse"];
                    };
                };
            };
        };
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculaListResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        name: string;
                        description?: string;
                        /** @enum {string} */
                        status?: "draft" | "active" | "archived";
                        /**
                         * @description Defaults to `letter_abc_redo` when omitted on create. Changing it later keeps saved grades; grades saved afterwards must be on the new scale.
                         * @enum {string}
                         */
                        grading_scale?: "letter_abc_redo" | "pass_redo";
                        total_weeks?: number;
                    };
                };
            };
            responses: {
                /** @description Existing Rails response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumResponseMutation"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        name?: string;
                        description?: string;
                        /** @enum {string} */
                        status?: "draft" | "active" | "archived";
                        /**
                         * @description Defaults to `letter_abc_redo` when omitted on create. Changing it later keeps saved grades; grades saved afterwards must be on the new scale.
                         * @enum {string}
                         */
                        grading_scale?: "letter_abc_redo" | "pass_redo";
                        total_weeks?: number;
                        base_updated_at: string;
                    };
                };
            };
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumResponseMutation"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/modules": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                curriculum_id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ModulesResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        name: string;
                        description?: string;
                        module_type?: string;
                        position: number;
                        total_days?: number;
                        day_offset?: number;
                        schedule_days?: string;
                    };
                };
            };
            responses: {
                /** @description Existing Rails response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ModuleResponseMutation"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/modules/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverModuleViewResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        base_updated_at: string;
                        name?: string;
                        description?: string;
                        module_type?: string;
                        position?: number;
                        total_days?: number;
                        day_offset?: number;
                        schedule_days?: string;
                    };
                };
            };
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ModuleResponseMutation"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/users": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["UsersListResponse"];
                    };
                };
            };
        };
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["UserUpdateResponse"];
                    };
                };
                /** @description School invitation request acknowledged */
                202: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolInviteAcceptedResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/users/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["UserDetailResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["UserUpdateResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/weekly_plan": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing Rails response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["WeeklyPlanResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/dashboard": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    /** @description Include pace summaries for the staff Students roster. */
                    include_student_pace?: boolean;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Existing student or staff dashboard */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverSchoolOverviewResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/modules/reorder": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                curriculum_id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        module_ids: number[];
                    };
                };
            };
            responses: {
                /** @description Successful response */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/instructor_assignments": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        /** Instructors assigned to a cohort, with their lesson editing access (admins) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortInstructorAssignmentsResponse"];
                    };
                };
            };
        };
        put?: never;
        /** Assign an instructor to a cohort (admins) */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        user_id: number;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortInstructorAssignmentResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/instructor_assignments/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                /** @description The instructor's user id */
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /** Remove an instructor from a cohort, with any lesson editing access there (admins) */
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    /** @description The instructor's user id */
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/instructor_assignments/{id}/lesson_editing": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                /** @description The instructor's user id */
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Give or remove an instructor's lesson editing access for this cohort (admins)
         * @description Records lesson_editing_granted or lesson_editing_revoked in activity events. Setting the current value again changes nothing.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    /** @description The instructor's user id */
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        can_edit_lessons: boolean;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortInstructorAssignmentResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/lessons/{id}/move": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Move a lesson to a day and place in any module of its curriculum (admins)
         * @description The lesson keeps its id, so learner data stays attached. dry_run returns the impact only. expected_impact is the impact the person confirmed from a dry run: the move recomputes it under its locks and is refused with code impact_changed (and the new impact) when it differs. 409 stale_editor when base_updated_at isn't current; 422 with code module_mismatch, release_day, archived, learner_access (learners with work couldn't open the lesson at its new place today, by the lesson page's access rule), impact_changed, or retry.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        module_id: number;
                        release_day: number;
                        position: number;
                        base_updated_at: string;
                        dry_run?: boolean;
                        /** @description The impact the person confirmed from a dry run of these same parameters. */
                        expected_impact?: {
                            learners_losing_access: number;
                            learners_gaining_access: number;
                            self_paced_learners: boolean;
                        };
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonMoveResult"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/lessons/{id}/duplicate": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Copy a lesson and its blocks as new rows, archived, after the original (admins)
         * @description No learner data is copied; the copy's blocks are new rows.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LessonResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/search": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Search records the current viewer can open; no global counts */
        get: operations["searchEverything"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/accessible": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List slim summaries of cohorts accessible to the signed-in user */
        get: operations["getAccessibleCohorts"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{id}/setup_readiness": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SetupReadinessResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{id}/verify_offering_price": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Verify the saved course offering price against Stripe (admin only) */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Saved price verified */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["OfferingPriceVerificationResponse"];
                    };
                };
                /** @description The saved price changed during verification */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Stripe unavailable or the saved price could not be verified */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/enrollments/bulk": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["BulkEnrollmentResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_offerings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PublicOfferingsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/safety/user_blocks": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    page?: number;
                    per_page?: number;
                    /** @description Only records by or about this person. An id that names nobody lists nothing. */
                    user_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SafetyUserBlocksResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SafetyUserBlocksResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/team_members/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description TeamMemberResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["TeamMemberResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/announcements": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** @description The updates feed. Readers get posted updates for their cohorts and the school; `scope=manage` gives staff the updates they can manage, with drafts only for their author and admins. With `scope=manage`, `status=draft` lists unscheduled drafts and `status=scheduled` lists scheduled ones (`sort=scheduled_asc`: next to go out first). */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AnnouncementsResponse"];
                    };
                };
            };
        };
        put?: never;
        /** @description Posts an update (`status` `published`, the default) or saves a draft (`draft`). Posting notifies the audience; a draft notifies nobody. A draft with `scheduled_for` is scheduled: the hourly tick posts it, notifying the audience once, at the first run at or after that time. */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["AnnouncementCreateRequest"];
                };
            };
            responses: {
                /** @description Created */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AnnouncementResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/announcements/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** @description One update; opening it marks the viewer's notification read. Staff who manage a posted update also get `read_summary`. */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AnnouncementResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        /** @description Deletes a draft (the response is its last state) or archives a posted update. */
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AnnouncementResponse"];
                    };
                };
            };
        };
        options?: never;
        head?: never;
        /** @description The author or an admin edits a draft, posts it (`status` `published`, notifying the audience once), or edits a posted update's title and body without notifying anyone again. A posted update's audience can't change. On a draft, `scheduled_for` schedules or reschedules it and `scheduled_for: null` cancels the schedule; posting a scheduled draft now clears it. Once posted, a schedule change returns 422. */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AnnouncementResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/curriculum_copy": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        /**
         * Preview Make a copy for this cohort (admins, and instructors with editing access for the cohort)
         * @description Dry run: the counts the copy would create and move, the other cohorts that keep the shared curriculum, and blockers (can_copy is false while any remain). 403 with code not_allowed for staff who can't copy for this cohort.
         */
        get: {
            parameters: {
                query: {
                    /** @description The curriculum the cohort uses now, as the editor saw it. */
                    source_curriculum_id: number;
                };
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumCopyPreviewResponse"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Make a copy for this cohort
         * @description Copies the shared curriculum, switches the cohort to the copy and moves the cohort's learner data (progress, submissions, release dates and every other content reference) to the copy's ids in one transaction. Learner progress and the cohort's submission windows are compared before and after; any difference rolls back (422 verification_failed). Old ids keep resolving for the cohort's learners. 201 when copied; 200 with already_copied when an earlier request made it, so a client that timed out can repeat the request and gets the same copy. 409 busy when the copy waited more than 5 s on someone else's lock or a statement ran past 30 s (nothing was copied; repeat the request); 409 content_moved (legacy) or cohort_source_mismatch (school-scoped) when the cohort no longer uses source_curriculum_id (reload). 403 not_allowed; 422 with code copy_not_needed, source_missing, source_archived, copied_before, unassigned_learner_work, media_missing, media_changed, verification_failed or invalid.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        source_curriculum_id: number;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumCopyResponse"];
                    };
                };
                /** @description Successful response */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumCopyResponse"];
                    };
                };
                /** @description Nothing was copied: busy (retry in a moment), content_moved (legacy mismatch), or cohort_source_mismatch (reload the cohort and copy its current curriculum). */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumCopyConflict"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/grading_queue": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * One page of the Grading workbench's queue (staff)
         * @description Attempts in the viewer's scope (the cohort named, or every cohort they teach; every cohort for an admin), filtered and counted on the server. Rows carry no answer text. Old module and lesson ids from before a cohort's copy resolve to the copy's when cohort_id is given.
         */
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                    /** @description ungraded (default): latest attempts with no grade. redo: latest attempts sent back. all: every attempt. */
                    filter?: "ungraded" | "redo" | "all";
                    module_id?: number;
                    student_id?: number;
                    lesson_id?: number;
                    /** @description Filter to latest submissions with a matching automated grade suggestion in opted-in cohorts. */
                    suggestion_outcome?: "suggest_b" | "suggest_pass" | "review_for_redo" | "no_suggestion" | "stale_evidence";
                    /** @description oldest (default) or newest first; ids break ties. */
                    sort?: "oldest" | "newest";
                    /** @description 1-based; past the end serves the last page. */
                    page?: number;
                    /** @description Default 50, at most 100. */
                    per_page?: number;
                    /** @description Serve the page that holds this submission, when it is in the list. */
                    focus_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GradingQueueResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/progress/student/{user_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                };
                header?: never;
                path: {
                    user_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful staff response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverLearnerProgressResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/progress/student/{user_id}/communication": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query: {
                    cohort_id: number;
                };
                header?: never;
                path: {
                    user_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful staff response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudentCommunicationResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful staff response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverCohortViewResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortSettingsInput"];
                };
            };
            responses: {
                /** @description Updated cohort settings */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortWorkspaceResponse"];
                    };
                };
                422: components["responses"]["422"];
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/learning_insights": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Learning evidence with link context */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningInsightContextResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/release_communications": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Cohort release communication preview and delivery status */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortReleaseCommunicationsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/learning_plan": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description LearningPlanManagement */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningPlanManagement"];
                    };
                };
            };
        };
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["LearningPlanUpdateRequest"];
                };
            };
            responses: {
                /** @description LearningPlanManagement */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningPlanManagement"];
                    };
                };
            };
        };
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/private_meetings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description PrivateMeetingsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PrivateMeetingsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/staff/private_meeting_configs": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Configure Meetings for a cohort. When class templates are on and setup defaults exist, activate them with a current assigned host. */
        post: operations["configurePrivateMeetings"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/staff/private_meetings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                    student_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description StaffPrivateMeetingsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ObserverMeetingHistoryResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/help_requests/{help_request_id}/replies": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Reply to a help request (staff), or follow up on one (the learner who asked)
         * @description Body: `{ "reply": { "body": string, "resolve": boolean, "client_request_id"?: string } }`. Without `resolve` the request stays active (an open request becomes acknowledged by the replier); with it the request is resolved. The learner is notified once, after the reply commits. `client_request_id` (8–64 letters, digits, `-` or `_`; one per reply attempt, reused on retry) makes a retry safe: if this author already saved a reply with that id on this request, that reply is returned with `replayed: true` and nobody is notified again, even when the first attempt resolved the request. The learner who asked may follow up on their own open or acknowledged request, before or after staff reply (`resolve` is ignored): the reply has `from_student: true`, the status, owner and `staff_response` stay as they were, and the owner (every cohort staff member when nobody owns it) is notified; the learner's response omits staff-only fields. 403 for other roles, or a learner whose course no longer offers instructor help; 404 outside the staff member's cohorts or for another learner's request, 422 for a blank or too-long reply, a malformed client request id, or a new reply on a resolved or canceled request. When called with an AgentPostingToken without `read` scope, returns only `{ help_request: { id, status, updated_at }, reply: { id }, replayed }`.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    help_request_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Reply saved */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["HelpRequestReplyCreateResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/support_queue": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                    student_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Scoped staff support queue */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_offerings/{slug}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    slug: string;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PublicCourseResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/dashboard/start_here": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        cohort_id: number;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StartHereDismissalResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/records/{type}/{id}/usage": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                type: "curriculum" | "module" | "lesson";
                id: number;
            };
            cookie?: never;
        };
        /**
         * Where a curriculum, module or lesson is used (staff only; instructors see only the cohorts they teach)
         * @description Cohorts with delivery, release dates and schedules, submission and help counts, copy history, and rubric/objective lesson lists. Students and unknown records get 404. Cache-Control: private, no-store.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    type: "curriculum" | "module" | "lesson";
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordUsageResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/records/{type}/{id}/detail": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                type: "recording" | "office_hour" | "private_meeting" | "learning_plan" | "channel" | "rubric" | "activity_event" | "recovery_plan" | "content_report" | "offering";
                id: number;
            };
            cookie?: never;
        };
        /**
         * A staff record page for a recording, office-hour session, private-meeting booking, learning plan, channel, rubric, activity event, return plan, community report or course offering
         * @description Staff only. Instructors open records in cohorts they teach, and a booking only when they host it; a rubric names only their cohorts and counts the rest. A community report and an offering's purchases are for admins. Students, other cohorts' staff and unknown records get 404. Cache-Control: private, no-store.
         */
        get: {
            parameters: {
                query?: {
                    /** @description Continue a recording's watchers after this cursor (the previous response's watchers_next_after). Other values start from the beginning. */
                    watchers_after?: number;
                    /** @description Continue an offering's purchases before this cursor (the previous response's purchases_next_before). Other values start from the beginning. */
                    purchases_before?: number;
                };
                header?: never;
                path: {
                    type: "recording" | "office_hour" | "private_meeting" | "learning_plan" | "channel" | "rubric" | "activity_event" | "recovery_plan" | "content_report" | "offering";
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["RecordDetailResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_outline": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    /** @description Include the self-paced question deadline or its estimate if the learner opens the course now. */
                    include_question_period?: boolean;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The learner's course outline, or one enrolled learner's for staff (student_id) */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CourseOutlineResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/my_work": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    /** @description The cohort to read; the learner's first readable enrollment otherwise. */
                    cohort_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The learner's own submitted work in one cohort */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MyWorkResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_checkouts/{id}/receipt": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: operations["getCourseReceipt"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submission_audits": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Success */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionAuditResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/submission_audits/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        content_digest: string;
                    };
                };
            };
            responses: {
                /** @description Success */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionAuditReviewResponse"];
                    };
                };
                /** @description The review requires content_digest. */
                400: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionAudit400Response"];
                    };
                };
                /** @description The content digest is stale. Reload the audit before reviewing the changed block. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionAuditConflictResponse"];
                    };
                };
                /** @description The block is not currently an audit candidate. */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SubmissionAudit422Response"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/course_packages/preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Preview a course package import (admins)
         * @description Admin-only. Validates a schema-v1 package (`package` object or `package_base64`) and names the curriculum it would update and the cohorts using it. Writes nothing.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CoursePackagePreviewResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CoursePackagePreviewResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/setup_checklist": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        /** Read setup progress for a template-created or copied cohort */
        get: operations["getCohortSetupChecklist"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Fill template and phase dates listed in the cohort setup checklist */
        patch: operations["updateCohortSetupDates"];
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/schedule_setup": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        /** List staff-only session drafts and pending Meetings setup */
        get: operations["getCohortScheduleSetup"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/schedule_setup/sessions/{id}/activate": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Activate a session draft with a fresh join URL verified by the signed-in host */
        post: operations["activateCohortSetupSession"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/schedule_setup/sessions/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /** Remove an unactivated session draft */
        delete: operations["discardCohortSetupSession"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/class_templates": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List current class templates and eligible staff in the selected school */
        get: operations["listClassTemplates"];
        put?: never;
        /** Save a school class template */
        post: operations["createClassTemplate"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/class_templates/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /** Archive a class template from the library */
        delete: operations["archiveClassTemplate"];
        options?: never;
        head?: never;
        /** Save a new version of a school class template */
        patch: operations["versionClassTemplate"];
        trace?: never;
    };
    "/api/v1/class_templates/{id}/cohorts": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Start an empty draft cohort from a class template version */
        post: operations["createCohortFromTemplate"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{id}/clone": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Clone a curriculum (admin only; no learner data) */
        post: operations["clone_curriculum"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/modules/{id}/clone": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Clone a module (admin only; no learner data) */
        post: operations["clone_module"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{id}/clone": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Copy a running cohort's setup or clone a cohort (admin only) */
        post: operations["clone_cohort"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/time_zone_preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Update your account time zone */
        patch: operations["updateTimeZonePreference"];
        trace?: never;
    };
    "/api/v1/editor_preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Save the signed-in person's editor mode and Enter-to-send choice */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["EditorPreferencesInput"];
                };
            };
            responses: {
                /** @description EditorPreferencesResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["EditorPreferencesResponse"];
                    };
                };
                /** @description An unknown mode, a non-boolean enter_sends, or neither field */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/github_app_installations": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List cohort installations (admin; both App gates required) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubAppInstallationsResponse"];
                    };
                };
            };
        };
        put?: never;
        /** Confirm installation with admin/cohort-bound state */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        state: string;
                        installation_id: number;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubAppConnectionResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/github_app_installations/prepare": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Prepare signed installation state (admin; both gates required) */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubAppPrepareResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/github_app/setup": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Confirm installation with admin/cohort-bound state */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        state: string;
                        installation_id: number;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubAppConnectionResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/webhooks/github": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Receive signed GitHub App webhooks (raw-body HMAC-SHA256 authenticated; no Clerk JWT) */
        post: {
            parameters: {
                query?: never;
                header: {
                    /** @description GitHub webhook event name (for example check_run, push, installation, installation_repositories, or ping). */
                    "X-GitHub-Event": string;
                    /** @description Unique GitHub webhook delivery identifier used for idempotent receipt deduplication. */
                    "X-GitHub-Delivery": string;
                    /** @description HMAC-SHA256 digest (`sha256=<64 lowercase hex chars>`) computed over the exact raw request body bytes sent. */
                    "X-Hub-Signature-256": string;
                };
                path?: never;
                cookie?: never;
            };
            /** @description Raw GitHub webhook JSON object payload (up to 1 MiB). HMAC-SHA256 in X-Hub-Signature-256 must be computed over the exact raw request body bytes sent. */
            requestBody: {
                content: {
                    "application/json": {
                        [key: string]: unknown;
                    };
                };
            };
            responses: {
                /** @description Signed webhook accepted and recorded or ignored */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubWebhookReceiptResponse"];
                    };
                };
                /** @description Missing required GitHub headers or invalid JSON body */
                400: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Missing or invalid X-Hub-Signature-256 signature */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Webhook payload exceeds 1 MiB limit */
                413: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Public webhook rate limit exceeded */
                429: {
                    headers: {
                        /** @description Rate-limit window in seconds before retrying. */
                        "Retry-After"?: number;
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRateLimitError"];
                    };
                };
                /** @description Webhook secret unconfigured or durable storage unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/github_repository_bindings": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List own or admin-managed enrollment bindings (both gates required) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubRepositoryBindingsResponse"];
                    };
                };
            };
        };
        put?: never;
        /** Save or verify own or admin-managed enrollment repository binding */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        full_name: string;
                        github_app_installation_id: number;
                        curriculum_module_id: number | null;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubRepositoryBindingResponse"];
                    };
                };
                /** @description Concurrent binding save or content moved during curriculum copy; reload and retry */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/github_repository_bindings/{id}/verify": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Save or verify own or admin-managed enrollment repository binding */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubRepositoryBindingResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/github_identity/prepare": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Prepare one-use GitHub user authorization for own active App-enabled enrollment */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubIdentityPrepareResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/github_identity/callback": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Prove own GitHub identity with signed state and server-side PKCE token exchange */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        state: string;
                        code: string;
                    };
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["GithubIdentityConnectResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/pace": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        /** A learner's personal start and pace (the learner, or staff who teach the cohort) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description PersonalPaceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PersonalPaceResponse"];
                    };
                };
            };
        };
        /** Choose or change a pace; staff can also set the personal start */
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["PersonalPaceUpdateRequest"];
                };
            };
            responses: {
                /** @description PersonalPaceResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["PersonalPaceResponse"];
                    };
                };
            };
        };
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/extensions": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        /** Get learner extensions (staff cohort scope) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Extension history */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerExtensionsResponse"];
                    };
                };
                /** @description Not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        /** Post learner extensions (staff cohort scope) */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["LearnerExtensionInput"];
                };
            };
            responses: {
                /** @description Extension history */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerExtensionsResponse"];
                    };
                };
                /** @description Not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Invalid extension */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/extensions/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
                id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /** Delete learner extensions (staff cohort scope) */
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        reason: string;
                    };
                };
            };
            responses: {
                /** @description Extension history */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerExtensionsResponse"];
                    };
                };
                /** @description Not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Invalid extension */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        /** Patch learner extensions (staff cohort scope) */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["LearnerExtensionUpdateInput"];
                };
            };
            responses: {
                /** @description Extension history */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerExtensionsResponse"];
                    };
                };
                /** @description Not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Invalid extension */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/nudges": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        /** Reminders sent to one learner (staff cohort scope) */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Reminder history */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearnerNudgesResponse"];
                    };
                };
                /** @description Not found */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohort_email_preference": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read the selected school's cohort email preference */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description School cohort email preference */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreferenceResponse"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Active school membership or cohort email feature required */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Set the selected school's optional cohort email preference */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailPreferenceUpdateRequest"];
                };
            };
            responses: {
                /** @description School cohort email preference */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailPreferenceResponse"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Active school membership or cohort email feature required */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Explicit boolean required */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        trace?: never;
    };
    "/api/v1/study_helper/readiness/{user_id}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                user_id: number;
            };
            cookie?: never;
        };
        get?: never;
        /**
         * Set a learner's study helper readiness
         * @description School admins, or staff who teach a cohort the learner is enrolled in. The learner must be an active or pending student on the school's roster. A real change is audited.
         */
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    user_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperReadinessSetRequest"];
                };
            };
            responses: {
                /** @description Readiness as saved */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReadinessSetResponse"];
                    };
                };
                /** @description Not staff, or not assigned to teach a cohort for this learner */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not an active or pending student on this school's roster, or an unknown cohort */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Invalid status or family_notified_on */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        post?: never;
        /**
         * Clear a learner's study helper readiness
         * @description Same access and roster rules as setting it. Clearing a learner with no readiness changes nothing.
         */
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    user_id: number;
                };
                cookie?: never;
            };
            requestBody?: {
                content: {
                    "application/json": components["schemas"]["StudyHelperReadinessClearRequest"];
                };
            };
            responses: {
                /** @description Readiness cleared */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReadinessClearResponse"];
                    };
                };
                /** @description Not staff, or not assigned to teach a cohort for this learner */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not an active or pending student on this school's roster, or an unknown cohort */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/panel": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Read the hint helper panel for one exercise
         * @description For the signed-in learner: whether the helper is available on the block now, the disclosure and whether they accepted it, and their latest conversation on the block. Staff and observers are refused.
         */
        get: {
            parameters: {
                query: {
                    cohort_id: number;
                    content_block_id: number;
                    /** @description Optional conversation id to open instead of the latest conversation on this exercise, honoured only when it belongs to the learner and this exercise and has not expired. */
                    thread?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The panel state */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperPanelResponse"];
                    };
                };
                /** @description Not a learner here, or an unknown cohort or block */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/disclosure_acks": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Accept the hint helper disclosure
         * @description Records that the learner accepted this disclosure version. Accepting again keeps the first record.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperDisclosureAckRequest"];
                };
            };
            responses: {
                /** @description Accepted */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperDisclosureAckResponse"];
                    };
                };
                /** @description Not a learner here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description The disclosure changed; the response carries the current one */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperDisclosureChanged"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/turns": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Send a message to the hint helper
         * @description Screens the message, sends it to the provider and answers with the whole checked reply (never streamed), saved in the learner's conversation. Every outcome after the turn exists answers 200 with its status. The availability check runs on the request, again before the provider call and again before the reply is served. One message per learner is in progress at a time: a resent client_request_id returns the same turn (in_progress while it runs, then its outcome) and never starts a second one, and a different message sent meanwhile ends as another_in_flight. A turn uses one of the learner's daily messages only when its reply or the fallback is saved; busy, budget and provider failures don't use one. Over the per-minute limits (6 per learner, 30 per school) a turn ends burst_limited, at the daily limit limit_reached, and at the school's monthly cap budget_stop, each before any provider call.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperTurnRequest"];
                };
            };
            responses: {
                /** @description The turn's outcome */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTurnResponse"];
                    };
                };
                /** @description The helper isn't available for this learner and exercise, or not a learner here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description The named conversation isn't the learner's */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description The disclosure isn't accepted yet, or the request id was used for a different message */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTurnRefusal"];
                    };
                };
                /** @description Missing or too-long message, code that is malformed or over its bounds (code_too_long), or an invalid request id */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/threads/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Reread one of the learner's hint helper conversations
         * @description For the signed-in learner: one of their own conversations at this school, such as an earlier question on an exercise, with only the messages they saw. Staff and observers are refused.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The conversation */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperThreadResponse"];
                    };
                };
                /** @description Not a learner here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not one of the learner's conversations here */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/ask_leon": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Ask the instructor from the hint helper (guided cohorts)
         * @description For learners in a cohort with the Support queue. With no open or acknowledged help request on the exercise, creates one with the exercise as its context; with one, adds the learner's follow-up to it instead. The named conversation (the learner's own on the same cohort and exercise) is linked to the request once, and gets one Ask Leon flag per request. Staff are notified as for any request or follow-up. A retried send with the same client_request_id returns what the first saved and notifies nobody again.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperAskLeonRequest"];
                };
            };
            responses: {
                /** @description The request created or followed up */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperAskLeonResponse"];
                    };
                };
                /** @description Not a learner here, or the course doesn't take help requests from this learner now (self-paced, guided help ended, help requests off, or not an exercise) */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description The named conversation isn't the learner's on this cohort and exercise */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Missing or too-long message, or a missing or invalid request id */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/help_request_links/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Open a hint helper conversation linked to a help request
         * @description For staff who see the request and may read the conversation (school admins and staff assigned to its cohort): the same view as opening the conversation. Each open is logged with the reader and time (conversation_read, help_request_link).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The conversation */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperConversationResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not a link the viewer may open, or its conversation has expired */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Maintenance: the read writes an audit event, so it waits until maintenance ends */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/help_request_links/{id}/transcript": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Copy the transcript of a conversation linked to a help request
         * @description For the same readers as the linked conversation: plain text of what the learner saw. Each copy is logged with the reader and time (conversation_read, transcript_copy).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The transcript */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTranscriptResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not a link the viewer may open, or its conversation has expired */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Maintenance: the read writes an audit event, so it waits until maintenance ends */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/dm_cards/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Open a hint helper conversation attached to a direct message
         * @description For staff who can read the direct message and the conversation (school admins and staff assigned to its cohort): the same view as opening the conversation. Each open is logged with the reader and time (conversation_read, dm_card).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The conversation */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperConversationResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not a direct message card the viewer may open, or its conversation has expired */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Maintenance: the read writes an audit event, so it waits until maintenance ends */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/dm_cards/{id}/transcript": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Copy the transcript of a conversation attached to a direct message
         * @description For the same readers as the direct message card: plain text of what the learner saw. Each copy is logged with the reader and time (conversation_read, transcript_copy).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The transcript */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTranscriptResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not a direct message card the viewer may open, or its conversation has expired */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Maintenance: the read writes an audit event, so it waits until maintenance ends */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/conversations": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * List a cohort's hint helper conversations
         * @description For school admins and staff assigned to the cohort: the cohort's conversations, most recent first, 25 to a page, with the learner, exercise, dates, message count, highest step and flags. Filter by flag. No message text.
         */
        get: {
            parameters: {
                query: {
                    /** @description The cohort, at this school */
                    cohort_id: number;
                    /** @description flagged for any flag, or one flag kind */
                    flag?: "flagged" | "blocked_reply" | "reached_step_4" | "repeated_answer_requests" | "many_new_threads" | "worrying" | "ask_leon";
                    page?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description One page of conversations */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperConversationsResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Unknown cohort, or one the viewer doesn't teach */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Unknown filter, or a page outside 1 to 10,000 */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/conversations/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Open one hint helper conversation
         * @description For school admins and staff assigned to the conversation's cohort: every message in order, blocked replies included and marked, the learner's code as sent, steps, error turns and the version set. Each open is logged with the reader and time (conversation_read).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The conversation */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperConversationResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not a conversation the viewer may read */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Maintenance: the read writes an audit event, so it waits until maintenance ends */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/conversations/{id}/transcript": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Copy a hint helper conversation's transcript
         * @description For the same readers as the conversation: plain text of what the learner saw, without blocked replies or any other staff-only message. Each copy is logged with the reader and time (conversation_read, transcript_copy).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The transcript */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTranscriptResponse"];
                    };
                };
                /** @description Not staff here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not a conversation the viewer may read */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Maintenance: the read writes an audit event, so it waits until maintenance ends */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/alert_conversations/{flag_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Open the conversation behind a worrying-message alert
         * @description For the platform owner only, at any school and without a membership there: the staff view of the worrying flag's conversation, read-only. Logged like any read (conversation_read, alert_link). Anyone else gets 404.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    /** @description A worrying flag */
                    flag_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The conversation */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperConversationResponse"];
                    };
                };
                /** @description Not the platform owner, or not a worrying flag */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/alert_conversations/{flag_id}/transcript": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Copy the transcript of the conversation behind a worrying-message alert
         * @description For the platform owner only: plain text of what the learner saw, without staff-only messages. Logged (conversation_read, transcript_copy). Anyone else gets 404.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    /** @description A worrying flag */
                    flag_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The transcript */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTranscriptResponse"];
                    };
                };
                /** @description Not the platform owner, or not a worrying flag */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * The weekly review
         * @description For the platform owner only, at every school without a membership there: this week's sample (each school's school-local week) and how many conversations were sampled, reviewed and marked a problem in each recent week. Anyone else gets 404.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The review */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReviewResponse"];
                    };
                };
                /** @description Not the platform owner */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/usage": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Hint helper monthly spend and daily message counts
         * @description For the platform owner only, at every school without a membership there: current school-local billing month spend (settled, held, committed, remaining, budget_reached) against the study_helper budget and learner-sent messages per day over the last 14 school-local days (today included, test cohorts included, helper replies excluded). Turns with no model reply store no message, so messages refused at a limit, blocked by the screen, or lost to a provider failure aren't counted. Covers every school with a study_helper budget, spend this month, or learner messages in the 14-day window. Read-only; returns no learner identity or message text. Anyone else gets 404 (403 for observers).
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Per-school monthly spend and 14-day message counts */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReviewUsageResponse"];
                    };
                };
                /** @description Not the platform owner */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/sample": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Sample conversations for this week's review
         * @description For the platform owner only. Tops the week's open sample up to 10, drawn at random from live conversations whose last message is in each school's last seven local days and that aren't already in that school's review week, so sampling again never duplicates a mark. Anyone else gets 404.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The review after sampling */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReviewSampleResponse"];
                    };
                };
                /** @description Not the platform owner */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/problems": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * The evaluation backlog: every Problem mark
         * @description For the platform owner only: every live Problem mark from every week, most recently marked first, 25 to a page. Anyone else gets 404.
         */
        get: {
            parameters: {
                query?: {
                    page?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description One page of Problem marks */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReviewProblemsResponse"];
                    };
                };
                /** @description Not the platform owner */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Unknown page (invalid_page) */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/marks/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        /**
         * Mark a sampled conversation Fine or Problem
         * @description For the platform owner only. Sets the verdict and an optional short note. A change writes one review_marked audit event with the conversation id and verdict, never the note. Anyone else gets 404.
         */
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    /** @description A review mark */
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperReviewMarkRequest"];
                };
            };
            responses: {
                /** @description The mark as saved */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReviewMarkResponse"];
                    };
                };
                /** @description Not the platform owner, or no live mark on a live conversation */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Invalid verdict or note (invalid_verdict, invalid_note) */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/marks/{id}/conversation": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Open a sampled conversation
         * @description For the platform owner only, at any school: the staff view of the conversation, read only. Logged (conversation_read, weekly_review) before anything is returned. Anyone else gets 404.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    /** @description A review mark */
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The conversation and its mark */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperReviewConversationResponse"];
                    };
                };
                /** @description Not the platform owner, or no live mark on a live conversation */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/marks/{id}/transcript": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Copy the transcript of a sampled conversation
         * @description For the platform owner only: plain text of what the learner saw, without staff-only messages. Logged (conversation_read, transcript_copy). Anyone else gets 404.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    /** @description A review mark */
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The transcript */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTranscriptResponse"];
                    };
                };
                /** @description Not the platform owner, or no live mark on a live conversation */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/review/marks/{id}/eval_case": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Build a synthetic evaluation case from a Problem mark
         * @description For the platform owner only, on a live mark whose verdict is problem. Validates staff-written turns against learner identity, payload screening, template placeholder and copy checks, stores nothing, writes no audit row, and returns the synthetic case data and YAML snippet to paste into pilot_cases.yml. Observers get 403; anyone else gets 404.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    /** @description A Problem review mark */
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperEvalCaseRequest"];
                };
            };
            responses: {
                /** @description Synthetic candidate evaluation case data and YAML */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperEvalCaseResponse"];
                    };
                };
                /** @description Observer accounts cannot access weekly review */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Not the platform owner, or no live mark on a live conversation */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Mark is not a Problem, exercise ref is missing/ambiguous/identifying, learner content was purged, YAML reload failed, or one or more turns were refused */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperEvalCaseErrorResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/ladders": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * List a learner's hint ladder per exercise in a cohort
         * @description For school admins and staff who teach the cohort: each exercise where the learner has a hint helper conversation in this cohort, with the step the latest conversation is on, the highest step reached, the example budget used and the last reset. Counts and steps only, never conversation text.
         */
        get: {
            parameters: {
                query: {
                    /** @description The cohort, at this school */
                    cohort_id: number;
                    /** @description A learner on the cohort's roster */
                    user_id: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The learner's ladders, latest conversation first */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperLaddersResponse"];
                    };
                };
                /** @description Not staff here, or not assigned to teach the cohort */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Unknown cohort, or the learner isn't on its roster */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/ladder_resets": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Reset a learner's hint ladder on one exercise
         * @description For school admins and staff who teach the cohort. Every conversation of the learner's on the exercise in this cohort goes back to the first step, and their example budget there is restored. Errors already read and the code already shown still count. A reply already being written still arrives but leaves the reset alone. Audited as ladder_reset.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["StudyHelperLadderResetRequest"];
                };
            };
            responses: {
                /** @description The exercise's ladder after the reset */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperLadderResetResponse"];
                    };
                };
                /** @description Not staff here, or not assigned to teach the cohort */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description Unknown cohort or exercise, or the learner isn't on its roster */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/study_helper/turns/{client_request_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Read back one of the learner's hint helper turns
         * @description For a panel whose send lost its answer (a dropped connection or a reload mid-turn): the learner's own turn at this school, with the same body a send answers with. Read only. A turn still in progress past its deadline reads as interrupted.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    client_request_id: string;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The turn's status, and its conversation once completed */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTurnResponse"];
                    };
                };
                /** @description Not a learner here */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
                /** @description No turn of the learner's has this id here: the send never arrived, or a purge deleted it */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["StudyHelperTurnRefusal"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/nudge_preferences": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** The learner's reminder preference */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Reminder preference */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["NudgePreferenceResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Turn optional reminders on or off */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["NudgePreferenceUpdateRequest"];
                };
            };
            responses: {
                /** @description Reminder preference */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["NudgePreferenceResponse"];
                    };
                };
                /** @description learner_nudges_enabled must be true or false */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortSettingsInput"] & {
                        review_response_time?: string;
                        review_offer?: components["schemas"]["ReviewOffer"];
                    };
                };
            };
            responses: {
                /** @description Created cohort */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortCreatedResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/certificates/{code}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                code: string;
            };
            cookie?: never;
        };
        /** Verify a certificate without signing in */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    code: string;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CertificateVerificationResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CertificateVerificationResponse"];
                    };
                };
                404: components["responses"]["404"];
                429: components["responses"]["429"];
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/certificate": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        /** Read the signed-in learner’s certificate and completion status */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CourseCompletionResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CourseCompletionResponse"];
                    };
                };
                401: components["responses"]["401"];
                404: components["responses"]["404"];
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Change the printed name on the signed-in learner’s active certificate */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CertificateNameRequest"];
                };
            };
            responses: {
                /** @description CertificateVerificationResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CertificateVerificationResponse"];
                    };
                };
                401: components["responses"]["401"];
                404: components["responses"]["404"];
                422: components["responses"]["422"];
            };
        };
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/certificate/reissue": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Reissue a certificate as staff assigned to the cohort */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CertificateReasonRequest"];
                };
            };
            responses: {
                /** @description CertificateVerificationResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CertificateVerificationResponse"];
                    };
                };
                401: components["responses"]["401"];
                403: components["responses"]["403"];
                404: components["responses"]["404"];
                422: components["responses"]["422"];
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/enrollments/{enrollment_id}/certificate/revoke": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                enrollment_id: number;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Revoke a certificate as staff assigned to the cohort */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CertificateReasonRequest"];
                };
            };
            responses: {
                /** @description CertificateVerificationResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CertificateVerificationResponse"];
                    };
                };
                401: components["responses"]["401"];
                403: components["responses"]["403"];
                404: components["responses"]["404"];
                422: components["responses"]["422"];
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_checkouts/accept_guidelines": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Accept the current CSG guidelines for checkout */
        post: operations["acceptCheckoutGuidelines"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_checkouts": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Check pending purchases and additional courses available to this student */
        get: operations["listCourseCheckouts"];
        put?: never;
        /** Start or resume a Stripe Checkout session for an eligible course offering */
        post: operations["createCourseCheckout"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_checkouts/{id}/status": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read local checkout confirmation status for a signed-in student purchase */
        get: operations["getCourseCheckoutStatus"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/feature_settings/changes": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description FeatureSwitchChangesResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["FeatureSwitchChangesResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/feature_settings/changes": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description FeatureSwitchChangesResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["FeatureSwitchChangesResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/school_identity": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** @description Previews the school resolved for the requesting admin, including the From line recipients see. */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SchoolIdentityResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolIdentityResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/schools": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SchoolsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/schools/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description SchoolResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: {
                content: {
                    "application/json": components["schemas"]["SchoolBrandUpdateRequest"];
                };
            };
            responses: {
                /** @description SchoolResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["SchoolResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/my_schools": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description MySchoolsResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["MySchoolsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{id}/github_sync_health": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description CohortGithubSyncHealthResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortGithubSyncHealthResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Class files and private student folders
         * @description Staff (admins, or instructors assigned to the cohort) get every ready class file, including `staff_only` staged files, and `student_folders`: one per active or paused enrollment, even with no files. Students with read access get `class_files` (ready, visible to students, available before any pause) and `my_files` (their own folder, same rules); they never receive `student_folders`. `can_upload_personal` is true only for a student whose enrollment is active and unexpired. 403 outside the viewer's cohorts.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFilesResponse"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Add a link or Learn Doc, or start a class file or student folder upload
         * @description With `kind: link` (no storage needed) saves a public https:// link and returns it ready (201 `{ file }`); http, javascript, data and file links, credentials, percent-encoded or non-ASCII hosts, single-label and local names, and private, shared (CGNAT), loopback, link-local, reserved (including 6to4 relay) and non-global or special-purpose IPv6 addresses (2001::/23 except its globally reachable sub-allocations, 6to4, documentation) (IPv4-mapped ones unwrapped) are refused (422). With `kind: doc` (no storage needed) saves a Learn Doc from `doc_content` Markdown and returns it ready (201 `{ file }`); null characters and page or script markup outside code blocks are refused (422). Otherwise creates a pending file and returns a presigned S3 POST. Omit `student_id` for a class file or link (staff only); pass an enrolled student's id for their private folder. Students may add only to their own folder, only while active, and only with `visibility: students`. Allowed upload types: PDF, Word, Excel, PowerPoint, CSV, text, Markdown, ZIP, PNG, JPEG, WebP, MP3, M4A and MP4, up to 100 MB; active types such as HTML, SVG and scripts are rejected (422). 503 for an upload when storage is not configured. Shares the uploads rate limit.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFileCreateInput"];
                };
            };
            responses: {
                /** @description Link or doc saved, or upload started */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileCreateResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/rename_folder": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Rename a class-file folder
         * @description Staff only. Moves every class file and link in `from_folder` to `to_folder` in one statement (student folders are unchanged) and returns how many moved. 422 for a blank source or a blank or longer than 80 character name.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFolderRenameInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFolderRenameResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /**
         * Delete a file and its stored objects
         * @description Staff may delete any file in the cohort; a student only files they uploaded to their own folder, and only while active (403 when paused, completed or expired). With `pending_only=true` it abandons an unfinished upload and refuses (422) once the file is published, so retrying after a lost `complete` never removes a published file. The file and all its versions are removed in one transaction that also queues every stored object for deletion; storage is cleaned right after it commits, and anything storage can't remove yet stays queued for retry.
         */
        delete: {
            parameters: {
                query?: {
                    pending_only?: boolean;
                };
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        /**
         * Rename, move, share or stage a file or link
         * @description Staff may change `title`, `description`, `folder`, `visibility` and a link's `external_url`; a student only `title`, `description`, `folder` and a link's `external_url` on items they added to their own folder, while active. A new link address is checked like a new link and reclassified. Other students' and staff files are 404 to a student. Renaming a Learn Doc is a doc save: it needs `base_doc_version` (409 with the latest doc when missing or stale), advances `doc_version` and keeps the old title and content in History.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFileUpdateInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileResponse"];
                    };
                };
                /** @description A Learn Doc rename whose base_doc_version is missing or stale */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocConflictResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/complete": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Publish an uploaded file
         * @description Checks the staged object's type and size, copies it to its published key, and marks the file ready. Repeating it on a ready file returns the file unchanged. 422 when the upload expired or does not match.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/download": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Short-lived download link
         * @description Returns an uncached presigned URL that downloads as an attachment. Students may download only ready class files visible to students and their own folder (others are 404), only if available before a pause (403), and the link never outlives course access. Pass `version_id` for an earlier version. A paused learner whose current version was published after the pause gets the newest earlier version. Links have no download (422).
         */
        get: {
            parameters: {
                query?: {
                    /** @description A ready version of this file (from `versions`). Paused learners may read only versions published before their pause (403). */
                    version_id?: number;
                };
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileDownloadResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Preview a file in the app
         * @description Same access, pause and expiry rules as `download`, and the same optional `version_id`. PDF, PNG, JPEG, WebP, MP3, M4A and MP4 return a short-lived inline `url` served with the file's allowlisted type; Markdown, text and CSV return up to 512 KB of UTF-8 `text` (with `truncated`), read by the API so no storage CORS is needed; Office files and ZIPs return `download_only` with metadata, as does a text file whose previewed bytes hold null bytes or page markup. Pages, SVGs, scripts and XML are never stored, so never served inline. 503 when a previewable type needs storage that is not configured; 422 for links.
         */
        get: {
            parameters: {
                query?: {
                    /** @description A ready version of this file (from `versions`). Paused learners may read only versions published before their pause (403). */
                    version_id?: number;
                };
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFilePreviewResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/copy_to_students": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Copy a class file, link or Learn Doc into every active student's folder
         * @description Staff only. The source must be a ready class file, link or Learn Doc shared with students (422 for anything else, including staff-only items); links and docs copy without storage, files need it (503). Each student gets the doc's current content as their own doc to edit. Students who already have a copy are skipped, so running it again reaches only newly enrolled students. Optional body `{ "folder": string }` names the folder for the copies; it defaults to the source's folder. Each recipient's enrollment is locked and rechecked before their copy is made; anyone paused, dropped or expired by then is skipped.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileCopyResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/versions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Published versions of a file
         * @description Ready versions, newest first, with `current` marking the one this viewer gets by default (for a paused learner, the newest published before the pause). Empty until a file gets a second version. Paused learners see only versions published before their pause. Same access rules as `download`.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileVersionsResponse"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Start uploading a new version
         * @description Staff on any published uploaded file; an active student on a published file they uploaded to their own folder (paused, completed and expired learners get 403). Creates a pending version and returns its presigned S3 POST; the original upload is archived as version 1 only when this version publishes. Same type and size rules as an upload (422); 422 for links and unpublished files; 503 without storage. Shares the uploads rate limit.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFileVersionCreateInput"];
                };
            };
            responses: {
                /** @description Version upload started */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileVersionUploadResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/versions/{version_id}/complete": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Publish an uploaded version
         * @description Checks the staged object's type, size and opening bytes (bound to its etag) like `complete`, copies it to its published key, marks the version ready and makes it the file's current version; the first publish archives the original upload as version 1. A learner paused or removed while it publishes gets 403 and the pending version is abandoned. Published versions are numbered without gaps. Repeating it on a ready version returns it unchanged. 422 when the upload expired, does not match, or changed while confirming.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                    version_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileVersionCompleteResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/doc": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Read a Learn Doc
         * @description The doc's Markdown with who saved it and when. Same access as `download`. A paused learner gets the newest state saved before their pause, read-only (`can_edit_doc: false`); a doc shared after the pause is 403. 422 for files and links.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Save a Learn Doc
         * @description Staff save any doc in the cohort; an active student saves docs in their own folder, including copies staff put there (403 when paused, completed or expired, and for class docs). Learners can't rename a copy staff put in their folder: its `title` is ignored. Send `base_doc_version` (the `doc_version` you loaded): when it is missing or the doc was saved since, nothing is saved and 409 returns the latest state. An unchanged save is a no-op. Revisions keep the original, each editor's last state, states left resting for 10 minutes, the state a paused learner was left with, and every `save_revision: true` save. Locks, in order: a learner writer's enrollment, the enrollments of everyone who can read the doc, then the doc, so a pause lands wholly before or after the save. Same content rules as creating a doc (422).
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortDocUpdateInput"];
                };
            };
            responses: {
                /** @description Saved */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocResponse"];
                    };
                };
                /** @description Saved by someone else since base_updated_at */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocConflictResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/revisions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Revisions of a Learn Doc
         * @description Up to 100 saved states, newest first, without their content. Paused learners see only states saved before their pause. 422 for files and links.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocRevisionsResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/revisions/{revision_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * One Learn Doc revision with its content
         * @description 404 for a revision of another doc or, for a paused learner, one saved after the pause.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                    revision_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocRevisionResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/revisions/{revision_id}/restore": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Restore a Learn Doc revision
         * @description Makes the revision's content (and title, for anyone who may rename the doc) the current doc. The state it replaces is always kept as a revision first, and the restored state is recorded as a new one ("Restored revision N"). Same permissions, locks and `base_doc_version` conflict check as saving.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                    revision_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortDocRestoreInput"];
                };
            };
            responses: {
                /** @description Restored */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocResponse"];
                    };
                };
                /** @description Saved by someone else since base_updated_at */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortDocConflictResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/review": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Change a student-folder item's review status
         * @description An active student sets `needs_review` or `none` on items in their own folder (cohort staff are notified when they ask for review); staff set any status on any student's item (`reviewed` notifies the student). 422 for class files and staff-only items; 403 for paused, completed or expired learners and for a student setting `reviewed`. A student's enrollment is locked before the file.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFileReviewInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/comments": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Review comments on a student-folder item
         * @description Oldest first. The student whose folder it is and cohort staff can read them; a paused learner sees only comments written before the pause. 422 for class files and staff-only items.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileCommentsResponse"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Comment on a student-folder item
         * @description The active student whose folder it is, or cohort staff. Up to 4,000 characters (422). A student's comment notifies cohort staff; a staff comment notifies the student. Notifications go out after the comment saves and never undo it. Shares the messages rate limit.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFileCommentCreateInput"];
                };
            };
            responses: {
                /** @description Comment saved */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileCommentResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/{id}/comments/{comment_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /**
         * Remove a review comment
         * @description Authors remove their own comments while they can write; staff remove any (403 otherwise).
         */
        delete: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                    comment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/import_curriculum": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Import the curriculum's template files
         * @description Staff only. Copies every ready template file of the cohort's curriculum that this cohort doesn't have yet into its class files (each template at most once, so it is safe to repeat). A new cohort already starts with every template. Uploads are copied in storage; ones storage can't copy (or every upload, without storage) count in `failed_count` and are retried by the next import; links and docs need none. Newly imported items marked `auto_copy_to_students` are then copied to every active learner's folder.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileImportResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/copy_from_cohort": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Copy another cohort's class files
         * @description Staff only, with access to both cohorts (403 otherwise). Copies the source cohort's ready class files, links and docs (never student folders) that this cohort hasn't copied yet; the same cohort is refused (422). Uploads storage can't copy count in `failed_count`. Newly copied items marked `auto_copy_to_students` are copied to every active learner's folder.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortFileCohortCopyInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileCohortCopyResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/grade_progress.csv": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Download a cohort's grades and progress as CSV
         * @description Requires the school and cohort grade_progress_csv switches and the same authorization as the cohort gradebook (admin or assigned instructor). A disabled switch or denied role returns 403. By default, archived learners are excluded. Every export excludes learners with a pending, processing, or completed data deletion request. A declined request alone does not exclude a learner. Returns one row per included learner and assigned completion step in published content, or one row with blank item fields when the learner has no steps. Uses the latest attempt and learner-visible saved grade. A review-required step that was marked complete without an attempt is Marked complete (no submission). An available review-required step with no submission or recorded completion is Missed (submissions closed) once its submission window closes. Pace fields are blank for archived learners and expired access. A complete export ends with Total rows: N. Served as a rate-limited, uncached attachment.
         */
        get: {
            parameters: {
                query?: {
                    /** @description Set to 1 to include eligible archived learners with Enrollment status Archived. Admin only. Assigned instructors requesting 1 receive 403. Omitted, empty, and 0 select the default roster. Other values return 422. */
                    include_former_learners?: "" | "0" | "1";
                };
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description UTF-8 CSV with headers and a byte order mark */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "text/csv": string;
                    };
                };
                /** @description The former learners parameter has an invalid value. */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiRequestError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/modules/{module_id}/submissions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Get a cohort module's staff gradebook
         * @description Returns the module exercises, submissions, and active learners. Each learner's statuses_without_attempt map uses exercise IDs as keys. Statuses use the learner's availability and effective submission cutoff, including extensions.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    module_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Module grading data */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortModuleGradebook"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/files/export_zip": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Download a folder as a ZIP
         * @description Learners may download only their own folder (`scope=my_files`, 403 for anything else), as they can read it: a paused learner gets the versions and doc states from before the pause. Staff download the class files (`scope=class`) or one enrolled student's folder (`scope=student` with `student_id`, 422 when not enrolled). `folder` narrows to one folder. Docs become `<folder>/<title>.md`, a folder's links `<folder>/Links.md`, and uploads keep their filenames; names are cleaned and made unique. Without storage, uploads are left out with a README.txt note (503 when only uploads would be exported). 422 for an empty export, more than 100 items, or more than 100 MB. Served `private, no-store` and rate limited.
         */
        get: {
            parameters: {
                query: {
                    scope: "my_files" | "class" | "student";
                    /** @description Required with `scope=student`. */
                    student_id?: number;
                    folder?: string;
                };
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description The ZIP archive */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/zip": string;
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Curriculum template files
         * @description Admins, and instructors teaching a cohort on this curriculum (403 otherwise, and always for learners). Every ready template file, link and doc. New cohorts on the curriculum start with a class copy of each; `Import from curriculum` brings in ones added later.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumFilesResponse"];
                    };
                };
            };
        };
        put?: never;
        /**
         * Start a template file upload
         * @description Admins only, on a draft or active curriculum (422 when archived). Creates a pending template and returns a presigned S3 POST; publish it with `complete`. Same allowed types and 100 MB limit as cohort files (422 otherwise). 503 when storage is not configured. Shares the uploads rate limit.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CurriculumFileUploadInput"];
                };
            };
            responses: {
                /** @description Upload started */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumFileUploadResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/links": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Add a template link
         * @description Admins only, on a draft or active curriculum (422 when archived). Saves a public https:// link, checked exactly like cohort links (422 otherwise).
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CurriculumLinkCreateInput"];
                };
            };
            responses: {
                /** @description Link saved */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumFileResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/docs": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Add a template Learn Doc
         * @description Admins only, on a draft or active curriculum (422 when archived). Saves a Markdown doc; null characters and page or script markup outside code blocks are refused (422).
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CurriculumDocCreateInput"];
                };
            };
            responses: {
                /** @description Doc saved */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumFileResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/{id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /**
         * Delete a template
         * @description Admins only, on a draft or active curriculum (422 when archived). With `pending_only=true` it only abandons an unfinished upload (422 once published). Stored objects are queued for deletion in the same transaction and removed after it commits. Cohort copies stay.
         */
        delete: {
            parameters: {
                query?: {
                    pending_only?: boolean;
                };
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description No content */
                204: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        options?: never;
        head?: never;
        /**
         * Edit a template
         * @description Admins only, on a draft or active curriculum (422 when archived). Changes details, sharing, auto-copy and, for docs, the Markdown. Auto-copy on a `staff_only` template is refused (422) unless it is being turned off. Changing a doc's content or title needs `base_doc_version` (409 with the latest doc when missing or stale). Cohorts keep the copies they already have.
         */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CurriculumFileUpdateInput"];
                };
            };
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumFileResponse"];
                    };
                };
                /** @description A doc change whose base_doc_version is missing or stale */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumDocConflictResponse"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/{id}/complete": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Publish a template upload
         * @description Admins only, on a draft or active curriculum (422 when archived). Checks the staged object's size and type, then its first bytes (bound to the object's etag), and copies it to the published key outside any database transaction (422 when it doesn't match, the upload expired or changed meanwhile; 404 when the upload was abandoned during the copy). Repeating it on a published template returns it.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumFileResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/{id}/doc": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * A template doc's Markdown
         * @description Admins and the curriculum's instructors. 422 for templates that aren't docs.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CurriculumDocResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/{id}/download": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Short-lived template download link
         * @description Admins and the curriculum's instructors. Links and docs have no download (422); 503 without storage.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFileDownloadResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/files/{id}/preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Preview a template upload
         * @description Admins and the curriculum's instructors. The same modes as cohort file previews.
         */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    curriculum_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortFilePreviewResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/transcriptions": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Transcribe a recorded voice draft
         * @description Validates uploaded M4A, WebM, or Ogg audio and returns a reviewable raw and lightly cleaned voice draft without sending.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Successful response */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["VoiceTranscriptionResponse"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/maintenance": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Check platform maintenance (writer-pause) status
         * @description Public, read-only status endpoint used by web and mobile clients to show a maintenance banner.
         */
        get: operations["getMaintenanceStatus"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/session": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Read current session without writing auth state
         * @description Read-only counterpart to POST /api/v1/sessions so signed-in learners and staff can reload and keep reading during scheduled maintenance.
         */
        get: operations["getSession"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/curricula/{curriculum_id}/optional_extras": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Preview making lesson videos optional extras in bulk (staff with lesson editing access)
         * @description Changes nothing. Lists the videos that would become optional, by lesson, and the lessons skipped because a required lesson must keep at least one required block. Archived lessons and videos that are already optional are left out.
         */
        get: operations["previewOptionalExtras"];
        put?: never;
        /**
         * Make previewed lesson videos optional extras (staff with lesson editing access)
         * @description Changes only the listed blocks that are still candidates, in one transaction with lessons locked in ascending id order. Each lesson is checked again under its lock; a lesson archived or moved since the preview, with nothing left to change, or that the required-block guard would break is skipped whole and reported in skipped. If the save collides with other writers nothing is saved and every lesson is reported as skipped. At most max_video_count block_ids per request; more is refused with 422 and code too_many_videos.
         */
        post: operations["applyOptionalExtras"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/office_hours": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Cohort office hours and live classes */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortOfficeHoursResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/attendance/sessions/{office_hour_id}/{occurrence}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    office_hour_id: number;
                    occurrence: string;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceSession */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceSession"];
                    };
                };
            };
        };
        put: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    office_hour_id: number;
                    occurrence: string;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": {
                        /** @description Revision returned by the last session read or save. */
                        revision: string;
                        records: {
                            enrollment_id: number;
                            /** @enum {string} */
                            status: "present" | "late" | "absent" | "excused";
                            note?: string | null;
                        }[];
                    };
                };
            };
            responses: {
                /** @description AttendanceSession */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceSession"];
                    };
                };
                /** @description The roster or marks changed. Reload attendance before saving. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content?: never;
                };
            };
        };
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/attendance/summary": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceSummaryResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceSummaryResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/attendance/schedule": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: {
                    before?: string;
                };
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceSchedule */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceSchedule"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/attendance/learners/{enrollment_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceHistory */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceHistory"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/me/attendance": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query: {
                    cohort_id: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceHistory */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceHistory"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/observer/cohorts/{cohort_id}/attendance/summary": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceSummaryResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceSummaryResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/observer/cohorts/{cohort_id}/attendance/learners/{enrollment_id}": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    enrollment_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceHistory */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceHistory"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/observer/attendance/notifications": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description AttendanceNotifications */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["AttendanceNotifications"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_deliveries": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read cohort email history as a school admin */
        get: {
            parameters: {
                query?: {
                    cursor?: string;
                    limit?: number;
                };
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description A bounded page of cohort email deliveries, newest first */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailHistoryPage"];
                    };
                };
                /** @description Invalid history pagination */
                400: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description History is unavailable to this school or role */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort is outside the selected school */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description History storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_timeline": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read the cohort email timeline */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Cohort email timeline and current review state */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTimeline"];
                    };
                };
                /** @description The selected school or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_schedule/approve": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Approve the reviewed cohort email schedule */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailScheduleApproval"];
                };
            };
            responses: {
                /** @description Cohort email timeline and current review state */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTimeline"];
                    };
                };
                /** @description The selected school or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The reviewed draft, template or activation changed */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Activation or schedule validation prevents the change */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_schedule/template": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Adopt a newer version for a cohort email draft entry */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailTemplateAdoption"];
                };
            };
            responses: {
                /** @description Cohort email timeline and current review state */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailTimeline"];
                    };
                };
                /** @description The selected school or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The reviewed draft, template or activation changed */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Activation or schedule validation prevents the change */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/learning_skip_dates": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List learning skip dates and published schedule projections for the selected school or cohort. */
        get: {
            parameters: {
                query?: {
                    cohort_id?: number;
                };
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description LearningSkipDatesIndexResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningSkipDatesIndexResponse"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Apply reviewed school holiday and cohort skip-date changes under lock after verifying the preview fingerprint. */
        patch: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["LearningSkipDatesApplyRequest"];
                };
            };
            responses: {
                /** @description LearningSkipDatesApplyResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningSkipDatesApplyResponse"];
                    };
                };
                /** @description The preview is stale and must be rerun, or another schedule write is in progress and the request can be retried. Neither conflict publishes changes. */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningSkipDatesApplyConflict"];
                    };
                };
                /** @description LearningSkipDatesValidationError */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningSkipDatesValidationError"];
                    };
                };
            };
        };
        trace?: never;
    };
    "/api/v1/learning_skip_dates/preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Preview the schedule impact, conflicts, and deadline-shortening warnings of adding or removing learning skip dates.
         * @description Modules are sequenced by their first nominal teaching slot. Curriculum position and then module ID break ties. Modules whose nominal dates overlap may continue to overlap as long as their distinct starts stay in order.
         */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path?: never;
                cookie?: never;
            };
            requestBody?: {
                content: {
                    "application/json": components["schemas"]["LearningSkipDatesPreviewRequest"];
                };
            };
            responses: {
                /** @description LearningSkipDatesPreviewResponse */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningSkipDatesPreviewResponse"];
                    };
                };
                /** @description LearningSkipDatesValidationError */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["LearningSkipDatesValidationError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_schedule/manual_sends": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Confirm one send of an approved manual cohort email */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailManualSendRequest"];
                };
            };
            responses: {
                /** @description The same confirmation was already queued */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailManualSendResult"];
                    };
                };
                /** @description The manual send is queued for the next eligible email tick */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailManualSendResult"];
                    };
                };
                /** @description The selected school or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The approved schedule, signer assignments or activation changed, or the request id was used for another email */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Activation, signer, cutoff or approved copy prevents the send */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_one_offs": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Open the one-off cohort email composer */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Signer choices, audience size and recent one-off emails */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailOneOffOptions"];
                    };
                };
                /** @description Only a current school admin can email a cohort directly, and only while cohort email is on */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        /** Confirm a previewed one-off cohort email */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailOneOffConfirmRequest"];
                };
            };
            responses: {
                /** @description The same confirmation was already queued */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailOneOffResult"];
                    };
                };
                /** @description Queued for the next eligible hourly email run */
                201: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailOneOffResult"];
                    };
                };
                /** @description Only a current school admin can email a cohort directly, and only while cohort email is on */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Activation, the copy or the signer changed since the preview, or the request id was used for another email */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The draft, signer, links or audience prevent the send */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_one_offs/preview": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Preview a one-off cohort email for a sample learner */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailOneOffDraft"];
                };
            };
            responses: {
                /** @description The rendered copy and the audience it would reach now */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailOneOffPreview"];
                    };
                };
                /** @description Only a current school admin can email a cohort directly, and only while cohort email is on */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The cohort is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The draft, signer or links cannot be sent */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_one_offs/{id}/confirm": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Confirm a held one-off cohort email again with a current signer */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailOneOffReconfirmRequest"];
                };
            };
            responses: {
                /** @description Unsent mail is queued again, or nothing was held */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailOneOffResult"];
                    };
                };
                /** @description Only a current school admin can email a cohort directly, and only while cohort email is on */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The one-off email is outside the selected cohort */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort email activation changed */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description The signer is unavailable or the email can no longer be sent */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_schedule/pause": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Pause new cohort email authorization */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Pause new cohort email authorization */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailDispatchStatus"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description School or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort or item is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Dispatch control validation failed */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort email storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_schedule/resume": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Resume cohort email authorization */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Resume cohort email authorization */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailDispatchStatus"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description School or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort or item is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Dispatch control validation failed */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort email storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_attention_items": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Read required cohort email attention */
        get: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                };
                cookie?: never;
            };
            requestBody?: never;
            responses: {
                /** @description Read required cohort email attention */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailAttention"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description School or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort or item is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort email storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/cohorts/{cohort_id}/email_attention_items/{id}/resolve": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Record a resolution for a cohort email issue */
        post: {
            parameters: {
                query?: never;
                header?: never;
                path: {
                    cohort_id: number;
                    id: number;
                };
                cookie?: never;
            };
            requestBody: {
                content: {
                    "application/json": components["schemas"]["CohortEmailAttentionResolution"];
                };
            };
            responses: {
                /** @description Record a resolution for a cohort email issue */
                200: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["CohortEmailAttentionItem"];
                    };
                };
                /** @description Authentication required */
                401: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description School or role cannot access the action */
                403: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort or item is outside the selected scope */
                404: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Prior outcome or resolution has changed */
                409: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Resolution is invalid or requires reconciliation or duplicate-risk acknowledgment */
                422: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Rate limit exceeded */
                429: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
                /** @description Cohort email storage is unavailable */
                503: {
                    headers: {
                        [name: string]: unknown;
                    };
                    content: {
                        "application/json": components["schemas"]["ApiError"];
                    };
                };
            };
        };
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/public/ai_disclosures": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** List school-scoped public AI feature disclosures for the privacy notice */
        get: operations["listPublicAiDisclosures"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_payment_events/{id}/check": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Check purchase payments with Stripe */
        post: operations["checkPayment"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/api/v1/course_payment_events/{id}/resolve": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Mark a payment alert as checked */
        post: operations["resolvePayment"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
}
export type webhooks = Record<string, never>;
export interface components {
    schemas: {
        RecordingSharing: {
            revision: string;
            token: string | null;
            eligible: boolean;
            stats: {
                total: number;
                anonymous: number;
                former: number;
                students: {
                    name: string;
                    plays: number;
                }[];
                next_after: number | null;
                since: string | null;
            };
        };
        GuestRecording: {
            session_token: string;
            media?: string;
            youtube?: string;
        } & (unknown | unknown);
        CohortUpdateEmailOptions: {
            activation_version: number;
            archived: boolean;
            signers: components["schemas"]["CohortEmailOneOffSigner"][];
            audience: {
                students: number;
            };
            send_window: components["schemas"]["CohortEmailSendWindow"];
            validity_days: number;
        };
        CohortUpdateEmailDraft: {
            title: string;
            /** @description The Update's Markdown, emailed as written. */
            body: string;
            /** @enum {string} */
            category: "required_logistics" | "optional";
            signer_role_key: string;
            /**
             * @description Defaults to learner_local when scheduled_for is set, or school when posting now.
             * @enum {string}
             */
            send_time?: "learner_local" | "school";
            /**
             * Format: date-time
             * @description ISO 8601 publication time with an explicit UTC offset when previewing a scheduled Update. Binds the preview digest to that instant and defaults send_time to learner_local.
             */
            scheduled_for?: string | null;
        };
        CohortUpdateEmailPreview: {
            preview: {
                /** @description Escaped HTML. */
                subject: string;
                /** @description Escaped HTML with allowed links. */
                body: string;
                signature: {
                    name: string | null;
                    title: string | null;
                };
                /** @description HTML. */
                footer: string;
                /** @enum {string} */
                category: "required_logistics" | "optional";
                signer: components["schemas"]["CohortEmailOneOffSigner"];
            };
            audience: {
                students: number;
            };
            send_window: components["schemas"]["CohortEmailSendWindow"];
            activation_version: number;
            /**
             * @description The send time this preview's digest covers.
             * @enum {string}
             */
            send_time: "learner_local" | "school";
            preview_digest: string;
        };
        /** @description "Also email" for a cohort Update, school admins only. `enabled: true` confirms the previewed email (all fields required); posting now then queues one email occasion. `enabled: false` turns it off, and stops unsent email of a posted Update. Omitted keeps a stored confirmation while the title, body, audience, cohort and scheduled_for are unchanged. A scheduled Update keeps it until the hourly run posts it and queues the email; changing the schedule, posting a scheduled draft now, or an instructor posting or scheduling requires a fresh confirmation or clears it. */
        CohortUpdateEmailRequest: {
            enabled: boolean;
            /** @enum {string} */
            category?: "required_logistics" | "optional";
            signer_role_key?: string;
            preview_digest?: string;
            activation_version?: number;
            /**
             * @description When each learner's copy goes: the send window in the learner's own time zone, or the school's. Defaults to learner_local for a scheduled Update and school when posting now; must match the preview.
             * @enum {string}
             */
            send_time?: "learner_local" | "school";
        };
        /** @description Shown to school admins while cohort email is on, for Updates with email options. */
        CohortUpdateEmailStatus: {
            /** @enum {string} */
            state: "off" | "confirmed" | "needs_confirmation" | "queued" | "sent" | "stopped";
            consent: boolean;
            category: string | null;
            /**
             * @description The confirmed send time (school when none was chosen).
             * @enum {string}
             */
            send_time: "learner_local" | "school";
            signer_role_key: string | null;
            confirmed_by: string | null;
            confirmed_at: string | null;
            cleared_reason: string | null;
            /** @description Individually addressed deliveries by outcome, once queued. */
            counts: {
                queued: number;
                sent: number;
                needs_review: number;
                not_sent: number;
            } | null;
        };
        StudyHelperReadinessSetRequest: {
            /** @enum {string} */
            status: "adult" | "minor_family_notified";
            /** @description YYYY-MM-DD, school time. Required for minor_family_notified, not allowed for adult, never in the future. */
            family_notified_on?: string | null;
            /** @description Cohort to record on the audit row. The learner must be enrolled in it. */
            cohort_id?: number;
        };
        StudyHelperReadinessClearRequest: {
            /** @description Cohort to record on the audit row. The learner must be enrolled in it. */
            cohort_id?: number;
        };
        /** @description A saved readiness row. The roster's StudyHelperReadiness has no user, setter or timestamp. */
        StudyHelperReadinessWritten: {
            user_id: number;
            /** @enum {string} */
            status: "adult" | "minor_family_notified";
            family_notified_on: string | null;
            set_by_user_id: number | null;
            /** Format: date-time */
            updated_at: string;
        };
        StudyHelperReadinessSetResponse: {
            readiness: components["schemas"]["StudyHelperReadinessWritten"];
        };
        StudyHelperReadinessClearResponse: {
            readiness: null;
        };
        /** @description Staff attestation per learner per school. No age, birth date or ID; no under-13 value. */
        StudyHelperReadiness: {
            /** @enum {string} */
            status: "adult" | "minor_family_notified";
            family_notified_on: string | null;
        };
        CohortEmailPhaseAnchor: {
            /** @enum {string} */
            kind: "cohort_start" | "cohort_end" | "module_start" | "module_end" | "date" | "offset";
            module_id?: number | null;
            /** Format: date */
            date?: string | null;
            /** @enum {string} */
            relative_to?: "cohort_start" | "cohort_end" | "phase_start" | "phase_end";
            phase_key?: string | null;
            days?: number | null;
        };
        CohortEmailPhaseBinding: {
            label: string;
            start_anchor?: components["schemas"]["CohortEmailPhaseAnchor"] | null;
            end_anchor?: components["schemas"]["CohortEmailPhaseAnchor"] | null;
            session_office_hour_id?: number | null;
            progress_module_ids?: number[];
        };
        CohortEmailApprovedResource: {
            key: string;
            label: string;
            /** Format: uri */
            url: string;
            allowed_audiences: ("students" | "pending_students" | "staff")[];
        };
        CohortEmailSequenceEntry: {
            key: string;
            template_key: string;
            template_version_id: number | null;
            variant_overrides: {
                [key: string]: boolean;
            };
        };
        CohortEmailSequence: {
            /** @enum {string} */
            mode: "inherit" | "custom";
            entries: components["schemas"]["CohortEmailSequenceEntry"][];
            omitted_keys: string[];
        };
        CohortEmailSendWindow: {
            weekdays?: ("monday" | "tuesday" | "wednesday" | "thursday" | "friday" | "saturday" | "sunday")[];
            start_minute?: number;
            end_minute?: number;
        };
        CohortEmailConfigurationTemplateOption: {
            id: number;
            template_key: string;
            version: number;
            name: string;
            cohort_id: number | null;
            /** Format: date-time */
            archived_at: string | null;
            selectable: boolean;
            recipient_local_send_window: boolean;
            variants: {
                key: string;
                /** @enum {string} */
                progress_filter: "not_started" | "started";
                enabled: boolean;
            }[];
        };
        CohortEmailRoleAssignments: {
            /** @description Opaque revision of the returned signer mappings for this cohort. */
            revision: string;
            roles: {
                role_key: string;
                label: string;
                default_title: string | null;
                staff_user_id: number | null;
                title_override: string | null;
                signature: {
                    name: string;
                    title: string | null;
                } | null;
                issue: {
                    /** @enum {string} */
                    code: "unmapped_signer" | "unavailable_signer";
                    message: string;
                } | null;
            }[];
            staff: {
                id: number;
                name: string;
            }[];
        };
        CohortEmailRoleAssignmentsUpdate: {
            /** @description Revision returned when the signer mappings were loaded. */
            revision: string;
            /** @description Changes keyed by sender role. Use null to remove a mapping. Omitted roles keep their current assignments. School signs with the configured brand name. */
            assignments: {
                [key: string]: {
                    staff_user_id: number;
                    title_override?: string | null;
                } | null;
            };
        };
        CohortEmailPreviewRequest: {
            recipient_user_id: number;
            template_key?: string;
            entry_key?: string;
        } & ({
            template_key: string;
        } | {
            entry_key: string;
        });
        CohortEmailPreview: {
            /** @description HTML-escaped subject text. */
            subject: string;
            /** @description HTML-escaped body text with safe link markup. */
            body: string;
            /** @description Category footer with safe school preference link markup for optional messages. */
            footer: string;
            timing?: {
                /** @enum {unknown} */
                status: "projected" | "frozen" | "awaiting_event" | "unresolved_date";
                /** Format: date-time */
                send_at: string | null;
                send_zone: string;
                school_zone: string;
                /** Format: date */
                target_date: string | null;
                /** Format: date-time */
                cutoff_at: string | null;
                school_fallback: boolean;
                /** @enum {unknown} */
                linked_lesson_access: "open" | "locked" | null;
                /** @enum {unknown} */
                trigger_event?: "purchase_fulfillment" | "first_course_open";
                /** Format: date */
                trigger_date?: string | null;
                trigger_zone?: string;
                /** Format: date */
                personal_start_date?: string | null;
            };
            /** @description Plain-text sender signature to append at the end. Both values are null when the body ends with a sender sign-off, indicated by {sender_name} or {sender_title} on the last non-blank line. An unavailable detail is also null. */
            signature: {
                name: string | null;
                title: string | null;
            };
        };
        CohortEmailPreviewRecipients: {
            recipients: {
                user_id: number;
                name: string;
                pending: boolean;
            }[];
        };
        CohortEmailPreviewError: {
            error: string;
            code: string;
            field?: string;
        };
        CohortEmailTestRequest: {
            template_key?: string;
            entry_key?: string;
        } & ({
            template_key: string;
        } | {
            entry_key: string;
        });
        CohortEmailTestStatus: {
            /** @description Verified primary email of the authenticated admin. */
            recipient_email: string;
            /** @description Remaining attempts in the rolling ten-minute window for this admin in the selected school. */
            admin_remaining: number;
            /** @description Remaining attempts shared by this school until midnight UTC. */
            school_remaining: number;
            /** @description Seconds until quota is available again. Zero means quota is currently available. */
            retry_after: number;
        };
        CohortEmailTestRateLimitError: {
            error: string;
            retry_after: number;
            /** @constant */
            code?: "test_quota_exhausted";
        };
        CohortEmailConfiguration: {
            phase_bindings: {
                [key: string]: components["schemas"]["CohortEmailPhaseBinding"];
            };
            class_schedule_override: string | null;
            approved_resource_links: components["schemas"]["CohortEmailApprovedResource"][];
            field_alias_bindings: {
                [key: string]: string | null;
            };
            /** @description Default phase aliases. A saved cohort binding, including null, takes precedence. */
            inherited_phase_alias_bindings?: {
                [key: string]: string | null;
            };
            sequence_overrides: components["schemas"]["CohortEmailSequence"];
            send_window_override: components["schemas"]["CohortEmailSendWindow"];
            /** Format: date-time */
            updated_at: string | null;
            school_time_zone: string;
            inherited_send_window: components["schemas"]["CohortEmailSendWindow"];
            validation_errors: components["schemas"]["CohortEmailTemplateIssue"][];
            resolved_phases: {
                [key: string]: {
                    /** Format: date */
                    start_date: string | null;
                    /** Format: date */
                    end_date: string | null;
                };
            };
            templates: components["schemas"]["CohortEmailConfigurationTemplateOption"][];
            modules: {
                id: number;
                name: string;
            }[];
            sessions: {
                id: number;
                name: string;
                /** Format: date */
                date: string;
            }[];
            roles: {
                [key: string]: {
                    label: string;
                    title?: string;
                };
            };
        };
        CohortEmailConfigurationUpdate: {
            cohort_email_configuration: {
                phase_bindings?: {
                    [key: string]: components["schemas"]["CohortEmailPhaseBinding"];
                };
                class_schedule_override?: string | null;
                approved_resource_links?: components["schemas"]["CohortEmailApprovedResource"][];
                field_alias_bindings?: {
                    [key: string]: string | null;
                };
                sequence_overrides?: components["schemas"]["CohortEmailSequence"];
                send_window_override?: components["schemas"]["CohortEmailSendWindow"];
                /** Format: date-time */
                updated_at?: string | null;
            };
        };
        CalendarSubscriptionGeneration: {
            /** @description Opaque generation from the current status or write response. */
            generation: string;
        };
        CalendarSubscriptionStatus: {
            available: boolean;
            active: boolean;
            /** @description Opaque generation from the current status or write response. */
            generation: string | null;
            /**
             * @description Present only when the school has paused calendar subscriptions while this link is active. The link can be revoked but not issued or replaced, and its feed is closed until the school turns subscriptions back on.
             * @constant
             */
            paused?: true;
        };
        CalendarSubscriptionLink: {
            /** @constant */
            available: true;
            /** @constant */
            active: true;
            /** @description Opaque generation from the current status or write response. */
            generation: string;
            /**
             * Format: uri
             * @description Private HTTPS feed URL returned once after issue or rotation.
             */
            url: string;
        };
        CalendarSubscriptionError: {
            error: string;
        };
        CalendarFeedThrottle: {
            error: string;
            retry_after: number;
        };
        ObserverInvitationResponse: {
            message: string;
        };
        ObserverCohortView: {
            cohort: {
                id: number;
                name: string;
                status: string;
                start_date: string | null;
                end_date: string | null;
                curriculum_name: string;
                enrolled_count: number;
                active_count: number;
                grade_progress_csv_available: boolean;
                modules: {
                    id: number;
                    name: string;
                    lessons: {
                        id: number;
                        title: string;
                    }[];
                }[];
                attendance_available?: boolean;
            };
        };
        ObserverCohortViewResponse: components["schemas"]["CohortWorkspaceResponse"] | components["schemas"]["ObserverCohortView"];
        ObserverSchoolOverview: {
            cohort_count: number;
            learner_count: number;
        };
        ObserverSchoolOverviewResponse: components["schemas"]["DashboardResponse"] | components["schemas"]["ObserverSchoolOverview"];
        ObserverLearnerProgress: {
            overall: {
                percentage: number;
            };
            modules: {
                id: number;
                name: string;
                progress_percentage: number;
                lessons: {
                    id: number;
                    title: string;
                    status: string;
                    completed: boolean;
                }[];
            }[];
        };
        ObserverLearnerProgressResponse: components["schemas"]["StudentWorkspaceProgressResponse"] | components["schemas"]["ObserverLearnerProgress"];
        ObserverModuleView: {
            module: {
                id: number;
                name: string;
                curriculum_id: number;
                lessons: {
                    id: number;
                    title: string;
                    lesson_type: string;
                    position: number;
                    release_day: number;
                }[];
            };
        };
        ObserverModuleViewResponse: components["schemas"]["ModuleResponse"] | components["schemas"]["ObserverModuleView"];
        ObserverMeetingHistory: {
            cohorts: {
                id: number;
                name: string;
                bookings: {
                    id: number;
                    cohort_id: number;
                    instructor_name: string;
                    student_name: string;
                    student_id: number;
                    starts_at: string;
                    ends_at: string;
                    status: string;
                    week_number: number;
                }[];
            }[];
        };
        ObserverMeetingHistoryResponse: components["schemas"]["StaffPrivateMeetingsResponse"] | components["schemas"]["ObserverMeetingHistory"];
        CohortModuleGradebook: {
            students: {
                user_id: number;
                statuses_without_attempt: {
                    [key: string]: "Marked complete (no submission)" | "Completed (no submission needed)" | "In progress" | "Upcoming" | "Not done yet" | "Missed (submissions closed)" | "Not submitted";
                };
            }[];
        };
        CohortFile: {
            id: number;
            cohort_id: number;
            /** @description Null for a class file; the student's user id for a private folder file. */
            student_id: number | null;
            /** @description The class file this was copied from. */
            source_file_id: number | null;
            /**
             * @description `file` is an upload, `link` a web address saved in a folder, `doc` a Learn Doc written and edited in the app.
             * @enum {string}
             */
            kind: "file" | "link" | "doc";
            folder: string;
            /** @enum {string} */
            visibility: "students" | "staff_only";
            title: string;
            description: string | null;
            /** @description Null for links. */
            filename: string | null;
            /** @description Null for links. */
            content_type: string | null;
            /** @description Null for links. */
            file_size: number | null;
            /** @description The https:// address of a link; null for files. */
            external_url: string | null;
            /**
             * @description Classified from the link's address; null for files.
             * @enum {string|null}
             */
            link_provider: "google_doc" | "google_sheet" | "google_slides" | "google_drive" | "figma" | "notion" | "canva" | "loom" | "github" | "web" | null;
            /** @description The current version (1 until a new version is published). For a paused learner, the newest version published before the pause. */
            version_number: number;
            /** @description Whether `preview` shows this file in the app. */
            previewable: boolean;
            /**
             * @description How `preview` shows the file; null for links.
             * @enum {string|null}
             */
            preview_mode: "pdf" | "image" | "audio" | "video" | "markdown" | "text" | "csv" | "download_only" | null;
            ready: boolean;
            ready_at: string | null;
            created_at: string;
            uploaded_by_name: string | null;
            /** @enum {string|null} */
            uploaded_by_role: "student" | "staff" | null;
            /** @description Whether this viewer may rename or delete the file. */
            can_manage: boolean;
            /**
             * @description Review state of a student-folder item. Students send their own items for review; staff mark them reviewed. A paused learner sees `none` unless it was reviewed before the pause.
             * @enum {string}
             */
            review_status: "none" | "needs_review" | "reviewed";
            reviewed_by_name: string | null;
            reviewed_at: string | null;
            /** @description Review comments this viewer can read (0 for class files and items hidden from students). */
            comment_count: number;
            /** @description For a Learn Doc: advances on every save, rename and restore; send it back as `base_doc_version`. Null for files and links, and for the state a paused learner reads. */
            doc_version: number | null;
            /** @description When the shown Learn Doc state was saved, ISO 8601 with microseconds. Null for files and links. */
            doc_updated_at: string | null;
            doc_updated_by_name: string | null;
            /** @description Whether this viewer may save this Learn Doc (false for other kinds). */
            can_edit_doc: boolean;
            /** @description The curriculum template file this class item was imported from. */
            source_curriculum_file_id: number | null;
            /** @description The other cohort's class item this was copied from. */
            source_cohort_file_id: number | null;
            /** @description When true (class items shared with students), every active learner gets their own copy, including learners who enroll later. */
            auto_copy_to_students: boolean;
        };
        CohortDocCreateInput: {
            /** @enum {string} */
            kind: "doc";
            /** @description Defaults to "Untitled doc". */
            title?: string;
            /** @description Markdown (GitHub flavored). No null characters, and no page or script markup outside code blocks (422). */
            doc_content?: string;
            description?: string;
            folder?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            student_id?: number;
        };
        CohortDocResponse: {
            file: components["schemas"]["CohortFile"];
            doc_content: string;
            /** @description Send it back as `base_doc_version`; null for the state a paused learner reads. */
            doc_version: number | null;
            /** @description When the shown state was saved, ISO 8601 with microseconds. */
            doc_updated_at: string;
            doc_updated_by_name: string | null;
            can_edit_doc: boolean;
            /** @description Revisions this viewer can see. */
            revision_count: number;
        };
        /** @description The doc was saved by someone else after `base_updated_at`; nothing was saved. Carries the latest state to load. */
        CohortDocConflictResponse: {
            error: string;
            file: components["schemas"]["CohortFile"];
            doc_content: string;
            /** @description Send it back as `base_doc_version`; null for the state a paused learner reads. */
            doc_version: number | null;
            /** @description When the shown state was saved, ISO 8601 with microseconds. */
            doc_updated_at: string;
            doc_updated_by_name: string | null;
            can_edit_doc: boolean;
            /** @description Revisions this viewer can see. */
            revision_count: number;
        };
        CohortDocUpdateInput: {
            doc_content: string;
            /** @description Ignored for a learner who can't rename the doc (a copy staff put in their folder). */
            title?: string;
            /** @description Note for the revision a named save records. */
            summary?: string;
            /** @description Record this save as its own revision. */
            save_revision?: boolean;
            /** @description The `doc_version` the editor loaded. Missing or stale: 409 with the latest doc, nothing saved. */
            base_doc_version: number;
        };
        CohortDocRevision: {
            id: number;
            cohort_file_id: number;
            revision_number: number;
            title: string;
            summary: string | null;
            edited_by_name: string | null;
            /** @description When the doc had this state. */
            created_at: string;
            content_length: number;
        };
        CohortDocRevisionDetail: {
            id: number;
            cohort_file_id: number;
            revision_number: number;
            title: string;
            summary: string | null;
            edited_by_name: string | null;
            /** @description When the doc had this state. */
            created_at: string;
            content_length: number;
            content: string;
        };
        CohortDocRevisionsResponse: {
            revisions: components["schemas"]["CohortDocRevision"][];
        };
        CohortDocRevisionResponse: {
            revision: components["schemas"]["CohortDocRevisionDetail"];
        };
        CohortDocRestoreInput: {
            /** @description The `doc_version` the editor loaded. Missing or stale: 409. */
            base_doc_version: number;
        };
        CohortFileReviewInput: {
            /** @enum {string} */
            review_status: "none" | "needs_review" | "reviewed";
        };
        CohortFileComment: {
            id: number;
            cohort_file_id: number;
            body: string;
            created_at: string;
            author_id: number;
            author_name: string;
            /** @enum {string} */
            author_role: "student" | "staff";
            /** @description Authors remove their own comments while they can write; staff remove any. */
            can_delete: boolean;
        };
        CohortFileCommentsResponse: {
            comments: components["schemas"]["CohortFileComment"][];
            can_comment: boolean;
        };
        CohortFileCommentResponse: {
            comment: components["schemas"]["CohortFileComment"];
        };
        CohortFileCommentCreateInput: {
            body: string;
        };
        CohortStudentFolder: {
            student_id: number;
            enrollment_id: number;
            student_name: string;
            student_email: string;
            /** @enum {string} */
            enrollment_status: "active" | "paused" | "expired";
            file_count: number;
            files: components["schemas"]["CohortFile"][];
            /** @description Items in this folder waiting for review. */
            needs_review_count: number;
        };
        CohortFilesResponse: {
            class_files: components["schemas"]["CohortFile"][];
            /** @description Students only. */
            my_files?: components["schemas"]["CohortFile"][];
            /** @description Staff only. */
            student_folders?: components["schemas"]["CohortStudentFolder"][];
            folders: string[];
            storage_configured: boolean;
            can_upload_personal: boolean;
        };
        CohortFileResponse: {
            file: components["schemas"]["CohortFile"];
            /** @description Learners who got a copy because this update turned on auto-copy. */
            auto_copied_count?: number;
        };
        CohortFileUploadResponse: {
            file: components["schemas"]["CohortFile"];
            upload_url: string;
            fields: {
                [key: string]: string;
            };
        };
        CohortFileDownloadResponse: {
            url: string;
            expires_in: number;
            filename: string;
        };
        CohortFileCopyResponse: {
            copied_count: number;
            skipped_count: number;
            files: components["schemas"]["CohortFile"][];
        };
        /** @description An upload returns the pending file and its presigned POST; a link or Learn Doc is returned ready. */
        CohortFileCreateResponse: components["schemas"]["CohortFileUploadResponse"] | components["schemas"]["CohortFileResponse"];
        CohortFilePreviewResponse: {
            /** @enum {string} */
            preview_mode: "pdf" | "image" | "audio" | "video" | "markdown" | "text" | "csv" | "download_only";
            filename: string;
            content_type: string;
            file_size: number;
            version_number: number;
            /** @description Set when an archived version row is shown. */
            version_id: number | null;
            /** @description Short-lived inline link for pdf, image, audio and video. */
            url: string | null;
            expires_in: number | null;
            /** @description UTF-8 text for markdown, text and csv, at most 512 KB. */
            text: string | null;
            /** @description True when the file is longer than the returned text. */
            truncated: boolean;
        };
        CohortFileVersion: {
            id: number;
            cohort_file_id: number;
            version_number: number;
            filename: string;
            content_type: string;
            file_size: number;
            note: string | null;
            ready_at: string | null;
            uploaded_by_name: string | null;
            current: boolean;
            /** @enum {string} */
            preview_mode: "pdf" | "image" | "audio" | "video" | "markdown" | "text" | "csv" | "download_only";
            previewable: boolean;
        };
        CohortFileVersionsResponse: {
            versions: components["schemas"]["CohortFileVersion"][];
        };
        CohortFileVersionUploadResponse: {
            version: components["schemas"]["CohortFileVersion"];
            upload_url: string;
            fields: {
                [key: string]: string;
            };
        };
        CohortFileVersionCompleteResponse: {
            file: components["schemas"]["CohortFile"];
            version: components["schemas"]["CohortFileVersion"];
        };
        CohortFolderRenameResponse: {
            updated_count: number;
            folder: string;
        };
        CohortFileCreateInput: components["schemas"]["CohortFileUploadInput"] | components["schemas"]["CohortLinkCreateInput"] | components["schemas"]["CohortDocCreateInput"];
        CohortFileUploadInput: {
            /** @enum {string} */
            kind?: "file";
            filename: string;
            content_type: string;
            file_size: number;
            title?: string;
            description?: string;
            folder?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            student_id?: number;
        };
        CohortLinkCreateInput: {
            /** @enum {string} */
            kind: "link";
            /** @description A public https:// address. Other schemes, credentials, localhost and private or link-local addresses are refused (422). */
            external_url: string;
            /** @description Defaults to the link's host. */
            title?: string;
            description?: string;
            folder?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            student_id?: number;
        };
        CohortFileVersionCreateInput: {
            filename: string;
            content_type: string;
            file_size: number;
            note?: string;
        };
        CohortFolderRenameInput: {
            from_folder: string;
            to_folder: string;
        };
        CohortFileUpdateInput: {
            title?: string;
            description?: string;
            folder?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            /** @description Links only: a new public https:// address. */
            external_url?: string;
            /** @description Required to rename a Learn Doc: the `doc_version` the editor loaded (409 when missing or stale). */
            base_doc_version?: number;
            /** @description Staff, class items shared with students only (422 otherwise). Turning it on copies the item to every active learner now and to anyone who enrolls later. */
            auto_copy_to_students?: boolean;
        };
        NotificationEntry: {
            school_slug?: string;
            destination: components["schemas"]["RecordDestination"] | null;
            destination_path: null | string;
            target_available: boolean;
            id: number;
            notification_type: string;
            title: string;
            body: null | string;
            path: string;
            read_at: null | string;
            created_at: string;
            actor: null | {
                id: number;
                full_name: string;
            };
            notifiable: {
                type: string;
                id: number;
            };
        };
        NotificationsResponse: {
            notifications: components["schemas"]["NotificationEntry"][];
            unread_count: number;
            meta: components["schemas"]["PaginationMeta"];
        };
        PaginationMeta: {
            page: number;
            per_page: number;
            total_count: number;
            total_pages: number;
            has_next_page: boolean;
            has_prev_page: boolean;
        };
        NotificationResponse: {
            notification: components["schemas"]["NotificationEntry"];
            unread_count: number;
        };
        MarkAllNotificationsReadResponse: {
            unread_count: number;
        };
        ActivityDestination: {
            id: null | string | number;
            context: {
                [key: string]: unknown;
            };
            anchor: {
                [key: string]: unknown;
            };
            /** @enum {string} */
            kind: "submission" | "lesson" | "recording";
            /** @description Present for lesson and recording destinations. */
            destination_path?: string;
            cohort_id: number;
            student_id: number;
            /** @description Present for lesson destinations. */
            lesson_id?: number;
            /** @description Present for lesson destinations. */
            content_block_id?: number;
            /** @description Present for submission destinations. */
            submission_id?: number;
            /** @description Present for recording destinations. */
            recording_id?: number;
        };
        ActivityEvent: {
            subject_user: {
                id: number;
                name: string;
                /** @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise. */
                role: string | null;
            };
            destination: null | components["schemas"]["ActivityDestination"];
            id: number;
            event_type: string;
            actor: {
                id: number;
                name: string;
                /** @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise. */
                role: string | null;
            };
            subject_user_id: number;
            cohort_id: null | number;
            cohort_name: null | string;
            record_type: null | string;
            record_id: null | number;
            /** @description Subject title when staff can open its destination; null otherwise. Learner personal history retains its existing labels. */
            record_label: null | string;
            /** @enum {string} */
            evidence: "server_record" | "player_reported";
            created_at: string;
        };
        ActivityEventsResponse: {
            recorded_since: null | string;
            activity_events: components["schemas"]["ActivityEvent"][];
            next_before_id: null | number;
        };
        HelpRequest: {
            id: number;
            cohort: {
                id: number;
                name: string;
            };
            context_type: components["schemas"]["HelpContextType"];
            context_source: components["schemas"]["HelpContextSource"];
            context_id: number;
            context_label: string;
            context_path: string;
            category: components["schemas"]["HelpCategory"];
            urgency: components["schemas"]["HelpUrgency"];
            status: components["schemas"]["HelpRequestStatus"];
            message: string;
            staff_response: null | string;
            acknowledged_at: null | string;
            resolved_at: null | string;
            canceled_at: null | string;
            created_at: string;
            updated_at: string;
            owner: null | {
                id: number;
                full_name: string;
            };
            /** @description Present for staff readers. */
            student?: {
                id: number;
                full_name: string;
                email: string;
            };
            destination: components["schemas"]["RecordDestination"] | null;
            context_destination: components["schemas"]["RecordDestination"] | null;
            /** @description Staff replies and the learner's follow-ups, oldest first. Requests resolved before replies existed have none; their one response is `staff_response`, which always mirrors the latest staff reply. */
            replies: components["schemas"]["HelpRequestReply"][];
            /** @description Staff readers of one request (show, update, reply) only; null when no plan was started from it or the cohort has follow-up plans switched off. Never sent to learners or in lists. */
            follow_up?: components["schemas"]["HelpRequestFollowUp"] | null;
            /** @description Staff readers of one request (show, update, reply) at a school: the hint helper conversations Ask Leon linked to it, oldest first. A conversation the reader can't open is left out. Never sent to learners or in lists. */
            conversation_links?: components["schemas"]["HelpRequestConversationLink"][];
        };
        /** @enum {string} */
        HelpContextType: "lesson" | "recording" | "exercise";
        /** @enum {string} */
        HelpContextSource: "primary" | "legacy";
        /** @enum {string} */
        HelpCategory: "concept" | "technical" | "instructions" | "feedback" | "other";
        /** @enum {string} */
        HelpUrgency: "normal" | "urgent";
        /** @enum {string} */
        HelpRequestStatus: "open" | "acknowledged" | "resolved" | "canceled";
        HelpRequestsResponse: {
            help_requests: components["schemas"]["HelpRequest"][];
        };
        HelpRequestResponse: {
            help_request: components["schemas"]["HelpRequest"];
            /** @description Present on create or duplicate create. */
            created?: boolean;
            /** @description Present on update. */
            status_changed?: boolean;
        };
        LessonDetail: {
            /** @description Present for students with an enrollment. */
            capabilities?: components["schemas"]["LearnerCapabilities"];
            id: number;
            curriculum_id: number;
            /** @description Present for students with an enrollment. */
            cohort_id?: number;
            module_id: number;
            /** @enum {string} */
            video_layout?: "stacked" | "playlist" | "steps";
            title: string;
            lesson_type: string;
            position: number;
            release_day: number;
            required: boolean;
            requires_submission: boolean;
            submission_type: string;
            content_blocks_count: number;
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
            archived_at: null | string;
            updated_at: string;
            objectives: components["schemas"]["LessonObjective"][];
            /** @description Present for students with an enrollment. */
            submission_window?: components["schemas"]["SubmissionWindowStatus"];
            /** @description Present for an active student reading a GitHub-sync lesson in an App-enabled cohort. Verification reflects saved Learn records. Revisions only describe accepted snapshots of the effective verified repository. */
            github_repository_status?: {
                /** @enum {string} */
                state: "needs_repository" | "needs_verification" | "verified";
                /** @enum {string} */
                scope?: "course" | "module";
                full_name?: string;
                revisions?: {
                    block_id: number;
                    /** Format: date-time */
                    captured_at: string;
                    short_sha: string;
                }[];
            };
            content_blocks: components["schemas"]["ContentBlockSummary"][];
            prev_lesson: null | {
                id: number;
                title: string;
            };
            next_lesson: null | {
                id: number;
                title: string;
            };
            /** @description Present for students with an enrollment. Where this lesson stands for the learner, from the server's one definition (LearnerProgress). Older servers omit it; clients then derive it with learnerLessonStatus. */
            learner_status?: components["schemas"]["LearnerLessonStatus"];
            /** @description Present for students with an enrollment. The lesson's handed-in steps (done or waiting for review), the count Today and Learn show for it. */
            completed_blocks?: number | null;
            /** @description Present for students with an enrollment. The lesson's steps that count toward completion. */
            total_blocks?: number | null;
            /** @description Present for students with an enrollment. The enrollment's single next step: the same lesson as the dashboard's continue_lesson and the plans' next_lesson. prev_lesson and next_lesson stay outline navigation. */
            next_step?: null | components["schemas"]["LearnerNextStep"];
            /** @description Present for students with an enrollment. */
            requires_github?: boolean;
            /** @description Present for students with an enrollment. */
            repository_name?: string | null;
            /** @description Present only when GET /api/v1/lessons/{id} named an id from before Make a copy for this cohort and returned the cohort's copy instead. Clients can replace the old id in their URL. */
            moved_from?: {
                /** @description The id the request named: the shared curriculum's lesson before this cohort's copy. */
                lesson_id: number;
                /** @description Old block id (string key) => this lesson's block id, for #block- links saved before the copy. */
                block_ids: {
                    [key: string]: number;
                };
            };
            learning_navigation?: components["schemas"]["LessonNavigation"];
            outline?: components["schemas"]["CourseOutline"];
            instructor?: {
                id: number;
                full_name: string;
                /** @enum {string} */
                role: "admin" | "instructor";
                avatar_url: string | null;
            } | null;
            /** @description Included when the lesson has a finite submission deadline (true while open, false once closed). Retained for backward compatibility with older mobile builds; clients should read submission_window directly. */
            show_personal_deadline?: boolean;
            /** @description Present when the learner can read one or more attachments from their cohort. */
            attached_recordings?: components["schemas"]["AttachedRecording"][];
            published?: boolean;
            /** @description Present for school-scoped learner lesson payloads. True only when the school has an active AI grading disclosure approval and both the school and cohort have AI grading assistance enabled. Derived notice flag; never exposes raw server-only feature switches. */
            ai_grading_notice_active?: boolean;
        };
        /**
         * @description Learner status vocabulary shared with web and mobile (fixtures/shared-logic-parity.json, statuses). awaiting_review: every step handed in, some waiting for review. redo: a step has Redo requested.
         * @enum {string}
         */
        LearnerLessonStatus: "done" | "awaiting_review" | "redo" | "in_progress" | "open" | "upcoming" | "closed";
        LearnerNextStep: {
            id: number;
            title: string;
            module_id: number;
        };
        LearnerCapabilities: {
            live_support: boolean;
            features: {
                [key: string]: boolean;
            };
            can_submit: boolean;
            read_only: boolean;
            /** @enum {string} */
            support_mode: "guided_help" | "course_question" | "none";
            support_expires_at: null | string;
            access_expires_at: null | string;
            support_instructor_id: null | number;
            /** Format: date-time */
            support_expires_if_opened_now?: string;
        };
        LessonObjective: {
            alignment_id: number;
            content_block_id: null | number;
            content_block_title: null | string;
            id: number;
            code: string;
            title: string;
            description: null | string;
            success_criteria: string;
            active: boolean;
            /** @description Present in management responses; omitted from embedded learning responses. */
            alignment_count?: number;
        };
        SubmissionWindowStatus: {
            week_number: number;
            submissions_close_at: null | string;
            submissions_closed: boolean;
            /** @enum {string} */
            status: "open" | "scheduled" | "closed";
            /** @description True when an active personal extension overrides the cohort or plan deadline. */
            extended?: boolean;
            /** @description Present in week summaries; omitted in lesson responses. */
            starts_on?: null | string;
            /** @description Present in week summaries; omitted in lesson responses. */
            ends_on?: null | string;
            /** @description Present in week summaries; omitted in lesson responses. */
            lessons_count?: number;
        };
        ContentBlockSummary: {
            id: number;
            block_type: string;
            position: number;
            title: null | string;
            body: null | string;
            video_url: null | string;
            filename: null | string;
            submission_type: null | string;
            effective_submission_type: null | string;
            submission_type_explicit: null | string;
            /** @description Exercise submission settings. `runner` (optional) configures the in-browser code runner on a text submission: `enabled` (boolean), `language` (`ruby` or `javascript`), `starter_code` (string, at most 20,000 characters) and `checks` (at most 20 `{ id, name, code }` objects with unique non-blank ids of at most 64 characters, names of at most 120 and code of at most 10,000); a null or empty `starter_code` or `checks` clears it. Checks run in browsers, never on the server: the student's, and the instructor's, which always runs these against the saved submission text. Other keys are kept as sent. */
            submission_config: {
                [key: string]: unknown;
            };
            metadata: {
                [key: string]: unknown;
            };
            s3_video_key: null | string;
            /** @description Present for staff readers. */
            s3_video_content_type?: null | string;
            /** @description Present for staff readers. */
            s3_video_size?: null | number;
            objective_ids: number[];
            rubric: null | components["schemas"]["Rubric"];
            knowledge_check: null | components["schemas"]["KnowledgeCheck"];
            /** @description Included for staff module show. */
            solution?: null | string;
            /**
             * @description Present for staff readers on exercise and code_challenge blocks. Controls whether the AI study helper may appear on the block.
             * @enum {string}
             */
            study_helper_setting?: "not_set" | "hints_on" | "no_ai_help";
            /** @description Present for staff readers on exercise and code_challenge blocks, and on any block carrying the mark. True when the block is marked as its course's final project for the AI study helper checks (set by the platform owner, or by a course package). */
            study_helper_final_project?: boolean;
            /** @description Present for staff readers on exercise and code_challenge blocks, and on any block carrying the mark. True when the block is marked as the one piece of work a course's review covers. */
            course_review_work?: boolean;
            /** @description Present for learners and student previews. True only when this block carries the course review mark and the learner's own cohort includes a project or check-card review. */
            course_review_included?: boolean;
            /**
             * @description Present on lesson reads for a learner, on exercise and code_challenge blocks, when the AI study helper is on for the learner's cohort. available: the helper panel may appear on the block now. unavailable: the block shows that the hint helper isn't available for it. Absent when the helper isn't on for the cohort, and for staff and observers. The server rechecks availability on every helper request, so this only decides what the page shows.
             * @enum {string}
             */
            study_helper_panel?: "available" | "unavailable";
            /**
             * @description Present for staff readers on exercise and code_challenge blocks set to Hints on. Where the block stands against its passing study helper block checks under the version set the server runs: passed (the panel may appear), not_yet_checked (paused: the block has no passing check yet) or answer_changed (paused: the staff solution or the text from the block's first details box on changed since its last passing check).
             * @enum {string}
             */
            study_helper_check?: "passed" | "not_yet_checked" | "answer_changed";
            /** @description Present for students with saved progress. */
            progress?: {
                status: string;
                completed_at: null | string;
                video_last_position: number | null;
                video_total_watched: number | null;
                completed_video_sections?: components["schemas"]["CompletedVideoSections"];
            };
            /** @description Present for students with submissions for this block. */
            submissions?: components["schemas"]["SubmissionBrief"][];
            has_s3_video: boolean;
            completion_required: boolean;
            /** @description Present for staff readers. */
            s3_video_uploaded_at?: string | null;
            /** @description Present for staff readers. */
            s3_video_uploaded_by?: string | null;
            /**
             * @description Per-block learner state from LearnerProgress for learner readers.
             * @enum {string}
             */
            learner_state?: "not_started" | "in_progress" | "submitted" | "redo_requested" | "complete";
            /** @description Authoritative duration of the original hosted upload (staff only). */
            s3_video_duration_seconds?: number | null;
            video_progress_sources?: components["schemas"]["VideoProgressSources"];
        };
        Rubric: {
            id: number;
            title: string;
            description: null | string;
            criteria: components["schemas"]["RubricCriterion"][];
            /** @description Present in management responses; omitted from embedded learning responses. */
            curriculum_id?: number;
            /** @description Present in management responses; omitted from embedded learning responses. */
            active?: boolean;
        };
        RubricCriterion: {
            id: number;
            title: string;
            description: string;
            objective_code: null | string;
            rating: null | "exceeds" | "meets" | "developing" | "redo";
            feedback: null | string;
            /** @description Present in management responses; omitted from embedded learning responses. */
            position?: number;
            /** @description Present in management responses; omitted from embedded learning responses. */
            learning_objective_id?: null | number;
        };
        KnowledgeCheck: {
            id: number;
            prompt: string;
            options: string[];
            objective_code: null | string;
            /** @description Present for staff readers. */
            learning_objective_id?: null | number;
            attempt_count: number;
            latest_attempt: null | components["schemas"]["KnowledgeCheckAttempt"];
            /** @description Present for staff readers. */
            correct_option?: number;
            /** @description Present for staff readers. */
            explanation?: string;
        };
        KnowledgeCheckAttempt: {
            id: number;
            selected_option: number;
            correct: boolean;
            correct_option: number;
            explanation: string;
            created_at: string;
        };
        SubmissionBrief: {
            id: number;
            submission_type: null | string;
            text: null | string;
            grade: null | string;
            feedback: null | string;
            graded_at: null | string;
            repo_url: null | string;
            pr_url: null | string;
            live_url: null | string;
            branch: null | string;
            commit_sha: null | string;
            notes: null | string;
            num_submissions: number;
            created_at: string;
            updated_at: string;
            github_issue_url: string | null;
            github_code_url: string | null;
        };
        LessonResponse: {
            lesson: components["schemas"]["LessonDetail"];
        };
        ExerciseCheckPolicyInput: {
            required_checks: string[];
            allowed_app_slugs?: string[] | null;
            allowed_branch?: string | null;
            expected_workflow_path?: string | null;
            expected_workflow_sha?: string | null;
        };
        ExerciseCheckPolicy: {
            id: number;
            content_block_id: number;
            version: number;
            active: boolean;
            required_checks: string[];
            allowed_app_slugs: string[];
            allowed_branch: string | null;
            expected_workflow_path: string | null;
            expected_workflow_sha: string | null;
            created_by_id: number | null;
            created_by_name: string | null;
            created_at: string | null;
            updated_at: string | null;
        };
        ExerciseCheckPolicyResponse: {
            content_block_id: number;
            active_policy: components["schemas"]["ExerciseCheckPolicy"] | null;
            versions: components["schemas"]["ExerciseCheckPolicy"][];
        };
        SubmissionGradeSuggestion: {
            id: number;
            submission_id: number;
            enrollment_id: number;
            content_block_id: number;
            exercise_check_policy_id: number | null;
            policy_version: number | null;
            commit_sha: string | null;
            /** @enum {string} */
            outcome: "suggest_b" | "suggest_pass" | "review_for_redo" | "no_suggestion" | "stale_evidence";
            /**
             * @description B with `suggest_b` (passing checks on an A / B / C / Redo curriculum), P with `suggest_pass` (on a Pass / Redo curriculum), otherwise null.
             * @enum {string|null}
             */
            suggested_grade: "B" | "P" | null;
            /** @enum {string} */
            reason_code: "all_required_checks_passed" | "required_check_failed" | "missing_policy" | "unverified_revision" | "missing_required_check" | "check_pending" | "check_inconclusive" | "untrusted_producer" | "workflow_tampered" | "branch_mismatch" | "stale_sha" | "stale_policy" | "superseded_submission";
            reason_summary: string;
            evidence: {
                [key: string]: unknown;
            };
            evaluated_at: string;
            stale_for_current_policy: boolean;
            /** @description True when check evidence is stale because of outcome, policy change, superseded attempt, commit SHA mismatch, or a suggested grade off the curriculum's current grading scale (B on Pass / Redo, Pass on A / B / C / Redo). */
            stale?: boolean;
            /** @enum {string|null} */
            decision: "accepted" | "overridden" | "dismissed" | null;
            override_reason: string | null;
            decided_by_id: number | null;
            decided_at: string | null;
            updated_at: string;
        };
        EvaluateGradeSuggestionResponse: {
            grade_suggestion: components["schemas"]["SubmissionGradeSuggestion"];
        };
        /** @description Approve several ungraded latest attempts with one passing grade. Staff only; every item must be in a cohort the viewer may see. */
        BatchGradeInput: {
            /**
             * @description P on Pass / Redo curricula, B on A / B / C / Redo curricula. Redo, A and C are graded individually; any other value is refused with 422.
             * @enum {string}
             */
            grade: "P" | "B";
            /** @description Optional feedback saved on every graded submission. */
            feedback?: string | null;
            /** @description Unique submission ids, at most 50. */
            items: {
                submission_id: number;
                /** @description The submission's updated_at (ISO 8601) as the reviewer saw it. A submission changed since is skipped as stale. */
                base_submission_updated_at: string;
                /** @description The exercise the reviewer loaded (batch_review's exercise.content_block_id). If a cohort copy has since remapped it, the item is skipped as content_moved. */
                expected_content_block_id: number;
                /** @description Optional: the exercise's updated_at as loaded. If the exercise was edited since (its checks or rubric, say), the item is skipped as exercise_changed. */
                expected_content_block_updated_at?: string | null;
            }[];
        };
        BatchGradeGradedItem: {
            submission_id: number;
            user_id: number;
            user_name: string;
            /** @enum {string} */
            grade: "P" | "B";
            graded_at: string;
            updated_at: string;
        };
        BatchGradeSkippedItem: {
            submission_id: number;
            /**
             * @description not_found also covers submissions outside the viewer's cohorts. superseded: a newer attempt exists. already_graded. stale: changed since base_submission_updated_at. content_moved: moved to a cohort copy (including after the review loaded). exercise_changed: the exercise was edited after the review loaded. learning_state_reset: the learner's progress was restarted. off_scale: the grade isn't on the curriculum's scale. rubric: the exercise uses a rubric and is graded individually.
             * @enum {string}
             */
            code: "not_found" | "superseded" | "already_graded" | "stale" | "content_moved" | "exercise_changed" | "learning_state_reset" | "off_scale" | "rubric";
            reason: string;
        };
        BatchGradeResponse: {
            graded: components["schemas"]["BatchGradeGradedItem"][];
            skipped: components["schemas"]["BatchGradeSkippedItem"][];
        };
        /** @description The request was malformed (only `errors`), or no item could be graded (`errors` with empty `graded` and every item in `skipped`). */
        BatchGrade422Response: {
            errors: string[];
            graded?: components["schemas"]["BatchGradeGradedItem"][];
            skipped?: components["schemas"]["BatchGradeSkippedItem"][];
        };
        /** @description An exercise with ungraded latest attempts in the batch review's scope. */
        BatchReviewExercise: {
            content_block_id: number;
            title: string;
            lesson_id: number;
            lesson_title: string;
            module_id: number;
            module_name: string;
            module_position: number | null;
            /** @description Ungraded latest attempts waiting here. */
            waiting: number;
            /** @description Rubric exercises are graded individually, never in a batch. */
            has_rubric: boolean;
            /** @enum {string} */
            grading_scale: "letter_abc_redo" | "pass_redo";
        };
        /** @description The chosen exercise: its summary plus what the cards need to show and check the answers. */
        BatchReviewExerciseDetail: {
            content_block_id: number;
            title: string;
            lesson_id: number;
            lesson_title: string;
            module_id: number;
            module_name: string;
            module_position: number | null;
            waiting: number;
            has_rubric: boolean;
            /** @enum {string} */
            grading_scale: "letter_abc_redo" | "pass_redo";
            /** @description The exercise's version: send it back as expected_content_block_updated_at. */
            updated_at: string;
            submission_type: string;
            filename: string | null;
            language_hint: string | null;
            /** @description Exercise submission settings. `runner` (optional) configures the in-browser code runner on a text submission: `enabled` (boolean), `language` (`ruby` or `javascript`), `starter_code` (string, at most 20,000 characters) and `checks` (at most 20 `{ id, name, code }` objects with unique non-blank ids of at most 64 characters, names of at most 120 and code of at most 10,000); a null or empty `starter_code` or `checks` clears it. Checks run in browsers, never on the server: the student's, and the instructor's, which always runs these against the saved submission text. Other keys are kept as sent. */
            submission_config: {
                [key: string]: unknown;
            };
        };
        /** @description One ungraded latest attempt on the chosen exercise, oldest first. */
        BatchReviewSubmission: {
            id: number;
            enrollment_id: number | null;
            latest_submission_id: number | null;
            user_id: number;
            user_name: string;
            cohort_id: number | null;
            cohort_name: string | null;
            num_submissions: number;
            created_at: string;
            /** @description Send back as base_submission_updated_at. */
            updated_at: string;
            submission_type: string;
            text: string | null;
            repo_url: string | null;
            github_code_url: string | null;
            pr_url: string | null;
            live_url: string | null;
            commit_sha: string | null;
            /** @description Present when the cohort has GitHub grade suggestions enabled and a suggestion exists. */
            grade_suggestion?: components["schemas"]["SubmissionGradeSuggestion"];
        };
        BatchReviewResponse: {
            /** @description Exercises with work waiting, most waiting first (at most 100). */
            exercises: components["schemas"]["BatchReviewExercise"][];
            /** @description content_block_id when given and visible, otherwise the exercise with the most waiting; null when nothing waits. */
            exercise: components["schemas"]["BatchReviewExerciseDetail"] | null;
            /** @description At most max_batch_size, oldest first. */
            submissions: components["schemas"]["BatchReviewSubmission"][];
            /** @description Ungraded latest attempts on the chosen exercise, including any beyond this page. */
            total_count: number;
            max_batch_size: number;
        };
        SubmissionGradeInput: {
            /**
             * @description P (Pass) or R on a Pass / Redo curriculum; A, B, C or R on an A / B / C / Redo curriculum (the submission's `grading_scale`). Another grade is refused with 422.
             * @enum {string}
             */
            grade: "A" | "B" | "C" | "R" | "P";
            /** @description ISO 8601 submission updated_at timestamp for optimistic concurrency. */
            base_submission_updated_at: string;
            feedback?: string | null;
            criterion_results?: {
                rubric_criterion_id: number;
                /** @enum {string} */
                rating: "exceeds" | "meets" | "developing" | "redo";
                feedback?: string | null;
            }[];
            /**
             * @description Optional explicit decision on an active grade suggestion; must be dismissed or match the computed decision for the saved grade.
             * @enum {string|null}
             */
            suggestion_decision?: "accepted" | "overridden" | "dismissed" | null;
            /** @description Optional single-line note explaining why the saved grade differs from the automated check suggestion. */
            suggestion_override_reason?: string | null;
        };
        GithubChecksResponse: {
            github_checks: components["schemas"]["GithubChecks"];
            /** @description Present on staff check refreshes when the submission's cohort has GitHub grade suggestions enabled and a suggestion exists. */
            grade_suggestion?: components["schemas"]["SubmissionGradeSuggestion"];
        };
        GithubIssueDelivery: {
            /** @enum {string} */
            status: "pending" | "delivered" | "failed" | "obsolete";
            /** @enum {string} */
            action: "open_or_comment" | "close";
            issue_url: string | null;
            attempts: number;
            last_error: string | null;
            delivered_at: string | null;
            updated_at: string;
        };
        RetryGithubIssueResponse: {
            submission: components["schemas"]["Submission"];
            github_issue_delivery: components["schemas"]["GithubIssueDelivery"];
        };
        Submission: {
            user_time_zone?: string;
            cohort_id: null | number;
            enrollment_id: null | number;
            id: number;
            latest_submission_id: null | number;
            content_block_id: number;
            user_id: number;
            user_name: string;
            submission_type: null | string;
            text: null | string;
            grade: null | string;
            /**
             * @description The grading scale of the submission's curriculum: grades are P or R on Pass / Redo, and A, B, C or R on A / B / C / Redo.
             * @enum {string}
             */
            grading_scale: "letter_abc_redo" | "pass_redo";
            feedback: null | string;
            graded_by: null | string;
            graded_at: null | string;
            github_issue_url: null | string;
            github_code_url: null | string;
            repo_url: null | string;
            pr_url: null | string;
            live_url: null | string;
            branch: null | string;
            commit_sha: null | string;
            notes: null | string;
            num_submissions: number;
            created_at: string;
            updated_at: string;
            content_block_title: string;
            content_block_type: string;
            lesson_id: number;
            lesson_title: string;
            module_id: number;
            module_name: string;
            module_position: number | null;
            filename: null | string;
            /** @description Exercise submission settings. `runner` (optional) configures the in-browser code runner on a text submission: `enabled` (boolean), `language` (`ruby` or `javascript`), `starter_code` (string, at most 20,000 characters) and `checks` (at most 20 `{ id, name, code }` objects with unique non-blank ids of at most 64 characters, names of at most 120 and code of at most 10,000); a null or empty `starter_code` or `checks` clears it. Checks run in browsers, never on the server: the student's, and the instructor's, which always runs these against the saved submission text. Other keys are kept as sent. */
            submission_config: {
                [key: string]: unknown;
            };
            language_hint: null | string;
            /** @description Present for staff in submission detail responses. */
            solution?: string | null;
            /** @description Present for staff in submission detail responses. */
            exercise_body?: string | null;
            /** @description Present for staff in submission detail responses. */
            exercise_video_url?: string | null;
            rubric: null | components["schemas"]["Rubric"];
            /** @description Present in detail, create, update and grade responses; omitted in lists. */
            github_checks?: components["schemas"]["GithubChecks"];
            /** @description Present for staff when a durable GitHub issue delivery exists for this submission. */
            github_issue_delivery?: components["schemas"]["GithubIssueDelivery"];
            /** @description Staff single-record views: whether saving a Redo opens or comments on a GitHub issue in the student's repository. */
            redo_posts_to_github?: boolean;
            /** @description Agent keys only, on the single-record view when redo_posts_to_github is true: the repository or existing issue a Redo would post to. */
            redo_github_destination?: string;
            /** @description Present only for staff when the submission's cohort has GitHub grade suggestions enabled and a suggestion exists. */
            grade_suggestion?: components["schemas"]["SubmissionGradeSuggestion"];
            cohort_name: string | null;
            /** @enum {string|null} */
            course_delivery: "program" | "guided" | "self_paced" | null;
            week_number: number | null;
            /** @description Included only for staff when an immutable GitHub revision was captured. Source is retained in text; historical attempts omit this field. */
            github_revision?: {
                /** @constant */
                version: 1;
                binding_id: number;
                repository_id: number;
                repository_full_name: string;
                paths: string[];
                content_digest: string;
                source_bytes: number;
                /** Format: date-time */
                captured_at: string;
                /** @description Captured workflow file integrity hashes when an exercise check policy specifies expected_workflow_path. */
                workflow_files?: {
                    [key: string]: {
                        present: boolean;
                        unreadable?: boolean;
                        oid?: string | null;
                        sha256?: string | null;
                    };
                };
            };
            attendance?: components["schemas"]["AttendanceSummary"];
        };
        GithubChecks: {
            head_sha: null | string;
            fetched_at: null | string;
            summary: {
                total: number;
                passed: number;
                failed: number;
                pending: number;
                neutral: number;
            };
            runs: components["schemas"]["GithubCheckRun"][];
        };
        GithubCheckRun: {
            id: number;
            external_id: number;
            name: string;
            workflow_name: null | string;
            app_slug: null | string;
            head_sha: string;
            status: string;
            conclusion: null | string;
            details_url: null | string;
            started_at: null | string;
            completed_at: null | string;
            fetched_at: string;
        };
        SubmissionResponse: {
            submission: components["schemas"]["Submission"];
        };
        SubmissionsListResponse: {
            submissions: components["schemas"]["Submission"][];
        };
        ProgressEntry: {
            id: number;
            content_block_id: number;
            status: string;
            completed_at: null | string;
        };
        ProgressListResponse: {
            progress: components["schemas"]["ProgressEntry"][];
        };
        ProgressUpdateInput: {
            content_block_id: number;
            /** @enum {string} */
            status: "not_started" | "in_progress" | "completed";
            cohort_id?: number;
            /** @description Opaque playback source returned by the lesson. */
            video_source?: string;
            /**
             * @description Set to 'player' only by legacy embed players on playback end. Honored only for embeddable YouTube or Vimeo links; other values are ignored.
             * @enum {string}
             */
            completion_source?: "player";
        };
        ProgressUpdateResponse: {
            progress: components["schemas"]["ProgressEntry"];
        };
        RecordingEntry: {
            id: string;
            cohort_id: number;
            title: string;
            url: string;
            date: null | string;
            recorded_date: null | string;
            description: null | string;
            /** @enum {string} */
            source: "youtube" | "vimeo" | "loom" | "direct" | "external";
            destination: components["schemas"]["RecordDestination"] | null;
            destination_path: string;
            cohort_name: string;
            /** @description Present only when supplied by a library item. */
            legacy_item_key?: null | string;
            learning_path?: string;
            learning_label?: string;
        };
        RecordingItem: {
            /** @description Present for library items; omitted for legacy external links. */
            legacy_item_key?: null | string;
            item_key: string;
            id: string | number;
            cohort_id: number;
            title: string;
            description: null | string;
            /** @enum {string} */
            source: "youtube" | "vimeo" | "loom" | "direct" | "external" | "uploaded";
            /**
             * @description Present for library items; omitted for legacy external links.
             * @enum {string}
             */
            status?: "draft" | "published";
            url: string | null;
            /** @description Present for legacy external links. */
            date?: null | string;
            recorded_date: null | string;
            /** @description Present for library items; omitted for legacy external links. */
            created_at?: string;
            /** @description Present for library items; omitted for legacy external links. */
            duration_seconds?: null | number;
            /** @description Present for library items; omitted for legacy external links. */
            duration_display?: null | string;
            /** @description Present for library items; omitted for legacy external links. */
            file_size_display?: string | null;
            /** @description Present for library items; omitted for legacy external links. */
            watch_progress?: null | components["schemas"]["S3RecordingWatchProgress"];
            destination: components["schemas"]["RecordDestination"] | null;
            destination_path: string;
            cohort_name: string;
            learning_path?: string;
            learning_label?: string;
        };
        S3RecordingWatchProgress: {
            last_position_seconds: number;
            total_watched_seconds: number;
            progress_percentage: number;
            completed: boolean;
            last_watched_at: null | string;
            /** @description Present in progress lists; omitted in nested recording progress. */
            recording_id?: number;
        };
        S3Recording: {
            id: number;
            cohort_id: number;
            title: string;
            description: null | string;
            /** @enum {string} */
            source: "youtube" | "vimeo" | "loom" | "direct" | "external" | "uploaded";
            url: null | string;
            content_type: null | string;
            file_size: null | number;
            file_size_display: null | string;
            duration_seconds: null | number;
            duration_display: null | string;
            /** @enum {string} */
            status: "draft" | "published";
            position: number;
            recorded_date: null | string;
            created_at: string;
            /** @description Present for staff readers. */
            s3_key?: string | null;
            /** @description Present for staff readers. */
            uploaded_by?: null | string;
            /** @description Present for students with saved watch progress. */
            watch_progress?: null | components["schemas"]["S3RecordingWatchProgress"];
            learning_path?: string;
            learning_label?: string;
            /** @description Present for staff. Explicit lesson attachments in selection order. */
            lessons?: components["schemas"]["RecordingLesson"][];
        };
        CohortRecordingsResponse: {
            recordings: components["schemas"]["S3Recording"][];
        };
        RecordingResponse: {
            recording: components["schemas"]["S3Recording"];
        };
        RecordingsResponse: {
            recordings: components["schemas"]["RecordingEntry"][];
            s3_recordings: components["schemas"]["StudentLibraryRecording"][];
            items: components["schemas"]["RecordingItem"][];
        };
        WatchProgressUpdate: {
            recording_id: number;
            last_position_seconds: number;
            total_watched_seconds: number;
            progress_percentage: number;
            completed: boolean;
            last_watched_at: null | string;
        };
        WatchProgressUpdateResponse: {
            watch_progress: components["schemas"]["WatchProgressUpdate"];
        };
        VideoProgressEntry: {
            content_block_id: number;
            last_position: number;
            total_watched: number;
            duration: null | number;
            status: string;
            completed: boolean;
            completed_video_sections?: components["schemas"]["CompletedVideoSections"];
            /** @description Reported ranges that no longer match the recording or lack observed watch time. */
            section_rejected_ranges?: string[];
            /** @description Wait this many seconds before resending pending ranges backed by sufficient observed watch time. */
            section_retry_after_seconds?: number;
        };
        VideoProgressResponse: {
            video_progress: components["schemas"]["VideoProgressEntry"];
        };
        VideoStreamResponse: {
            stream_url: string;
            video_progress: components["schemas"]["VideoStreamProgress"] | null;
            expires_at: string;
            /** @description Opaque source for this signed stream. */
            video_source?: string;
        };
        RecordDestination: {
            kind: string;
            id: string | number | null;
            context: {
                [key: string]: unknown;
            };
            anchor: {
                [key: string]: unknown;
            };
        };
        StudentLibraryRecording: {
            legacy_item_key: null | string;
            id: number;
            cohort_id: number;
            title: string;
            description: null | string;
            /** @enum {string} */
            source: "youtube" | "vimeo" | "loom" | "direct" | "external" | "uploaded";
            /** @enum {string} */
            status: "draft" | "published";
            url: string | null;
            recorded_date: null | string;
            created_at: string;
            duration_seconds: null | number;
            duration_display: null | string;
            file_size_display: string | null;
            watch_progress: null | components["schemas"]["S3RecordingWatchProgress"];
            destination: components["schemas"]["RecordDestination"] | null;
            destination_path: string;
            cohort_name: string;
            learning_path?: string;
            learning_label?: string;
        };
        VideoStreamProgress: {
            last_position: number | null;
            total_watched: number | null;
            status: string;
            duration: number | null;
        };
        VideoProgressInput: {
            last_position_seconds: number;
            total_watched_seconds: number;
            duration_seconds?: number;
            cohort_id?: number;
            watch_credit_version?: number;
            /** @description Opaque playback source returned by the lesson. */
            video_source?: string;
            /** @description Timestamp pairs (start:end) played continuously on this source. */
            completed_section_ranges?: string[];
        };
        WatchProgressInput: {
            last_position_seconds: number;
            total_watched_seconds: number;
            duration_seconds?: number;
            cohort_id?: number;
            watch_credit_version?: number;
            recording_id: number;
        };
        CommunityPolicy: {
            version: string;
            accepted: boolean;
            accepted_at: string | null;
            privacy_url: string;
            terms_url: string;
            deletion_url: string;
        };
        WorkspaceSummary: {
            id: number;
            name: string;
            slug: string;
            workspace_type: "cohort" | "community";
            status: "active" | "archived";
            cohort_id: number | null;
            cohort_name: string | null;
            description: string | null;
            member_count: number;
            can_manage: boolean;
            created_at: string;
            updated_at: string;
        };
        WorkspaceMember: {
            id: number;
            full_name: string;
            /** @description Present in the relevant role or response context. */
            email?: string;
            role: string;
            avatar_url: string | null;
            handle: string | null;
            membership_role: string;
        };
        WorkspaceDetail: {
            id: number;
            name: string;
            slug: string;
            workspace_type: "cohort" | "community";
            status: "active" | "archived";
            cohort_id: number | null;
            cohort_name: string | null;
            description: string | null;
            member_count: number;
            can_manage: boolean;
            created_at: string;
            updated_at: string;
            members: components["schemas"]["WorkspaceMember"][];
        };
        ChannelSummary: {
            id: number;
            workspace_id: number;
            workspace_name: string;
            workspace_type: "cohort" | "community";
            cohort_id: number | null;
            cohort_name: string | null;
            name: string;
            description: string | null;
            visibility: "cohort" | "staff_only";
            status: "active" | "archived";
            position: number;
            /** @description Agent keys only, on the single-channel view: whether students can see the channel under the current class chat settings. */
            learners_can_access?: boolean;
            can_post?: boolean;
            post_disabled_reason?: string | null;
            muted: boolean;
            unread_count: number;
            last_read_at: string | null;
            last_read_message_id: number | null;
            latest_message: {
                id: number;
                body: string;
                created_at: string;
                author_id?: number;
                author_name: string;
            } | null;
            created_at: string;
            updated_at: string;
        };
        MessageAttachment: {
            id: number;
            filename: string;
            content_type: string;
            byte_size: number;
            image: boolean;
            /** @description Included when stream URLs are requested and object storage is configured. */
            url?: string;
        };
        MessageReaction: {
            emoji: string;
            count: number;
            reacted: boolean;
            users: {
                id: number;
                full_name: string;
                avatar_url: string | null;
            }[];
        };
        ContentReport: {
            id: number;
            reason: "harassment" | "spam" | "inappropriate_content" | "safety_concern" | "other";
            details: string | null;
            status: "pending" | "reviewing" | "actioned" | "dismissed";
            created_at: string;
            resolved_at: string | null;
            reporter: {
                id: number;
                full_name: string;
                email: string;
                /** @description With schools off, the global role. With schools on, the person's active role in the report's school (the selected school for blocks), or null without one. */
                role: string | null;
            };
            reported_user: {
                id: number;
                full_name: string;
                email: string;
                /** @description With schools off, the global role. With schools on, the person's active role in the report's school (the selected school for blocks), or null without one. */
                role: string | null;
            };
            message: {
                id: number;
                body: string;
                channel_id: number | null;
                direct_conversation_id: number | null;
                created_at: string;
                conversation: components["schemas"]["ContentReportConversation"];
            } | null;
            reviewed_by: {
                id: number;
                full_name: string;
                email: string;
                /** @description With schools off, the global role. With schools on, the person's active role in the report's school (the selected school for blocks), or null without one. */
                role: string | null;
            } | null;
            resolution_note?: string | null;
        };
        DataDeletionRequest: {
            id: number;
            status: "pending" | "processing" | "completed" | "declined";
            retention_note: string | null;
            created_at: string;
            resolved_at: string | null;
            user: {
                id: number;
                full_name: string;
                email: string;
            };
            resolved_by: {
                id: number;
                full_name: string;
            } | null;
        };
        BlockedUser: {
            id: number;
            full_name: string;
            avatar_url: string | null;
            blocked_at: string;
        };
        MessageSourceType: "lesson" | "submission" | "help_request" | "intervention" | "study_helper_thread";
        MessageSourceSummary: {
            type: components["schemas"]["MessageSourceType"];
            id: number | null;
            title: string;
            lesson_id: number | null;
            cohort_id: number | null;
            learner_path: string | null;
            /** @description Present and true when the viewer can't open the record in their school: the card is a neutral placeholder with no title or link. */
            unavailable?: boolean;
        };
        ChannelMessage: {
            id: number;
            channel_id: number | null;
            direct_conversation_id: number | null;
            parent_message_id: number | null;
            body: string;
            mention_user_ids: number[];
            edited_at: string | null;
            deleted_at: string | null;
            pinned_at: string | null;
            pinned_by_id: number | null;
            created_at: string;
            updated_at: string;
            mine: boolean;
            /** @description Present for the message author; nullable if no client id was supplied. */
            client_message_id?: string | null;
            blocked: boolean;
            attachments: components["schemas"]["MessageAttachment"][];
            reply_count: number;
            sent_via_label: string | null;
            reactions: components["schemas"]["MessageReaction"][];
            source: components["schemas"]["MessageSourceSummary"] | null;
            /** @description Included for the author when the response computes readers. */
            read_receipts?: {
                count: number;
                users: {
                    id: number;
                    full_name: string;
                    avatar_url: string | null;
                }[];
            };
            author: {
                id: number;
                full_name: string;
                role: string;
                avatar_url: string | null;
            };
        };
        UserSummary: {
            time_zone?: string | null;
            /** @description Included in directory context; omitted by conversation participant serializers. */
            cohort_name?: string | null;
            id: number;
            full_name: string;
            /** @description Included in authorized directory context; omitted by conversation participant serializers. */
            email?: string;
            role: string;
            avatar_url: string | null;
            /** @description Included by REST people lists; absent from realtime conversation summaries. */
            handle?: string | null;
            /** @description Included in directory context; omitted by conversation participant serializers. */
            archived_at?: string | null;
            is_admin: boolean;
            is_staff: boolean;
        };
        DirectConversationSummary: {
            id: number;
            workspace_id: number;
            workspace_name: string;
            workspace_type: "cohort" | "community";
            cohort_id: number | null;
            cohort_name: string | null;
            title: string;
            status: "active" | "archived";
            muted: boolean;
            unread_count: number;
            last_read_at: string | null;
            last_read_message_id: number | null;
            latest_message: {
                id: number;
                body: string;
                created_at: string;
                author_id?: number;
                author_name: string;
            } | null;
            users: components["schemas"]["UserSummary"][];
            created_at: string;
            updated_at: string;
        };
        ChannelsResponse: {
            channels: components["schemas"]["ChannelSummary"][];
        };
        MessageWindowMeta: {
            oldest_message_id: number | null;
            newest_message_id: number | null;
            has_older: boolean;
            has_newer: boolean;
        };
        ChannelResponse: {
            channel: components["schemas"]["ChannelSummary"];
            /** @description Included on show responses only. */
            messages?: components["schemas"]["ChannelMessage"][];
            /** @description Included on show responses only. */
            pinned_messages?: components["schemas"]["ChannelMessage"][];
            /** @description Included on show responses only. */
            meta?: components["schemas"]["MessageWindowMeta"];
        };
        MessageResponse: {
            message: components["schemas"]["ChannelMessage"];
            /** @description Present for accepted messages whose delivery is pending. */
            delivery_pending?: boolean;
        };
        DirectConversationsResponse: {
            direct_conversations: components["schemas"]["DirectConversationSummary"][];
        };
        DirectConversationResponse: {
            direct_conversation: components["schemas"]["DirectConversationSummary"];
            /** @description Included on show responses only. */
            messages?: components["schemas"]["ChannelMessage"][];
            /** @description Included on show responses only. */
            pinned_messages?: components["schemas"]["ChannelMessage"][];
            /** @description Included on show responses only. */
            meta?: components["schemas"]["MessageWindowMeta"];
        };
        WorkspacesResponse: {
            workspaces: components["schemas"]["WorkspaceSummary"][];
        };
        WorkspaceResponse: {
            workspace: components["schemas"]["WorkspaceDetail"];
        };
        AvailableDirectUsersResponse: {
            users: components["schemas"]["UserSummary"][];
        };
        MessageAttachmentPresignResponse: {
            upload_url: string;
            fields: {
                [key: string]: string;
            };
            s3_key: string;
            max_size: number;
        };
        MessagePreferenceResponse: {
            preference: {
                target_type: string;
                target_id: number;
                muted: boolean;
            };
        };
        MessageSearchResponse: {
            results: {
                id: number;
                channel_id: number | null;
                direct_conversation_id: number | null;
                parent_message_id: number | null;
                body: string;
                mention_user_ids: number[];
                edited_at: string | null;
                deleted_at: string | null;
                pinned_at: string | null;
                pinned_by_id: number | null;
                created_at: string;
                updated_at: string;
                mine: boolean;
                /** @description Present for the message author; nullable if no client id was supplied. */
                client_message_id?: string | null;
                blocked: boolean;
                attachments: components["schemas"]["MessageAttachment"][];
                reply_count: number;
                sent_via_label: string | null;
                reactions: components["schemas"]["MessageReaction"][];
                source: components["schemas"]["MessageSourceSummary"] | null;
                /** @description Included for the author when the response computes readers. */
                read_receipts?: {
                    count: number;
                    users: {
                        id: number;
                        full_name: string;
                        avatar_url: string | null;
                    }[];
                };
                author: {
                    id: number;
                    full_name: string;
                    role: string;
                    avatar_url: string | null;
                };
                context: {
                    type: "channel" | "direct_conversation";
                    id: number;
                    label: string;
                    cohort_id: number | null;
                    workspace_id: number;
                };
            }[];
        };
        PushConfigResponse: {
            configured: boolean;
            public_key: string | null;
            missing: string[];
            /** @description Omitted only when push configuration falls back after an internal lookup error. */
            notifications_enabled?: boolean;
            /** @description Omitted only when push configuration falls back after an internal lookup error. */
            web_push_notifications_enabled?: boolean;
            /** @description Omitted only when push configuration falls back after an internal lookup error. */
            active_subscription_count?: number;
        };
        MessageNotificationPreferenceResponse: {
            notifications_enabled: boolean;
            active_subscription_count: number;
        };
        WebPushNotificationPreferenceResponse: {
            web_push_notifications_enabled: boolean;
            active_subscription_count: number;
        };
        CableTokenResponse: {
            token: string;
            expires_in: number;
        };
        SessionEnrollment: {
            id: number;
            cohort: {
                id: number;
                name: string;
                cohort_type: string;
                start_date: string;
                status: string;
                course_delivery: "program" | "guided" | "self_paced";
                features: {
                    [key: string]: boolean;
                };
                review_response_time?: string | null;
                /** @description Present for learners and student previews from the learner's cohort. */
                review_offer?: components["schemas"]["ReviewOffer"];
                /** @description Present for learners and student previews from the learner's cohort. */
                instructor_response_target?: string | null;
            };
            status: string;
            enrolled_at: string | null;
            access_expires_at: string | null;
            first_opened_at: string | null;
            support_expires_at: string | null;
        };
        ProfileEnrollment: {
            id: number;
            cohort_id: number;
            cohort_name: string;
            curriculum_name: string;
            status: string;
            enrolled_at: string | null;
            /** @description Whether the learner can still open this cohort (false once withdrawn or expired). */
            can_open: boolean;
            purchase_id?: number | null;
            access_expires_at?: string | null;
            /** @description Included when this enrollment has GitHub App access enabled. */
            github_app_enabled?: boolean;
            /** @description Included (true) only when this enrollment's cohort sends learner reminders. */
            learner_nudges_enabled?: boolean;
            /** @description Present when the course has certificates enabled or the enrollment has an active certificate. */
            course_completion?: components["schemas"]["CourseCompletionResponse"];
        };
        ThreadResponse: {
            root_message: components["schemas"]["ChannelMessage"];
            replies: components["schemas"]["ChannelMessage"][];
            meta: components["schemas"]["MessageWindowMeta"];
        };
        TimeZonePreference: {
            time_zone: string | null;
            /** @enum {string|null} */
            time_zone_source: "auto" | "manual" | null;
        };
        SessionUser: {
            time_zone?: string | null;
            /** @enum {string|null} */
            time_zone_source?: "auto" | "manual" | null;
            id: number;
            full_name: string;
            email: string;
            role: string;
            avatar_url: string | null;
            handle: string | null;
            is_admin: boolean;
            is_staff: boolean;
            maintenance_exempt?: boolean;
            /** @description Included in school-scoped sessions. Indicates the configured platform owner account. */
            is_platform_owner?: boolean;
            clerk_id: string;
            first_name: string | null;
            last_name: string | null;
            github_username: string | null;
            last_seen_at: string | null;
            community_policy: components["schemas"]["CommunityPolicy"] | null;
            /** @description Present for observers in the selected school. */
            observer_acknowledgement?: components["schemas"]["ObserverAcknowledgement"];
            editor_preferences: components["schemas"]["EditorPreferences"];
        };
        ProfileUser: {
            id: number;
            full_name: string;
            email: string;
            avatar_url: string | null;
            handle: string | null;
            first_name: string | null;
            last_name: string | null;
            github_username: string | null;
            github_identity?: components["schemas"]["GithubIdentity"];
        };
        ProfileShowUser: {
            id: number;
            full_name: string;
            email: string;
            avatar_url: string | null;
            handle: string | null;
            first_name: string | null;
            last_name: string | null;
            github_username: string | null;
            role: string | null;
            github_identity?: components["schemas"]["GithubIdentity"];
        };
        LearnerWorkExportStatus: {
            /** Format: uri */
            download_url: string | null;
            pending: boolean;
        };
        LearnerWorkExportQueued: {
            /** @enum {string} */
            status: "queued";
        };
        ProfileResponse: {
            user: components["schemas"]["ProfileShowUser"];
            enrollments: components["schemas"]["ProfileEnrollment"][];
        };
        ProfileUpdateResponse: {
            user: components["schemas"]["ProfileUser"];
        };
        SchoolConfig: {
            public_catalog_mode: string;
            name: string;
            product_name: string;
            support_email: string;
            site_url: string | null;
            time_zone: string;
            time_zone_label: string;
            features: {
                [key: string]: boolean;
            };
            id?: number;
            slug?: string;
            brand: components["schemas"]["SchoolBrand"];
        };
        SessionResponse: {
            school: components["schemas"]["SchoolConfig"];
            user: components["schemas"]["SessionUser"];
            enrollments: components["schemas"]["SessionEnrollment"][];
            /** @description Included when multi-school activation is enabled: the signed-in account's own active memberships in enabled schools. */
            schools?: components["schemas"]["SelectableSchool"][];
        };
        CommunityPolicyResponse: {
            community_policy: components["schemas"]["CommunityPolicy"];
        };
        ObserverAcknowledgementResponse: {
            observer_acknowledgement: components["schemas"]["ObserverAcknowledgement"];
        };
        ObserverAcknowledgement: {
            version: string;
            statements: string[];
            accepted: boolean;
            /** Format: date-time */
            accepted_at: string | null;
        };
        MobilePushConfig: {
            notifications_enabled: boolean;
            active_device_count: number;
        };
        MobilePushTokenResponse: {
            mobile_push_token: {
                id: number;
                platform: string;
                device_id: string | null;
                app_version: string | null;
                last_seen_at: string;
            };
        };
        PausedCalendarLinksChoiceRequiredError: {
            error: string;
            /** @constant */
            code: "paused_calendar_links_choice_required";
            paused_calendar_links: number;
        };
        FeatureSettingsData: {
            /** @description School settings only, while calendar_subscriptions is off: how many private calendar links are paused. Turning the switch back on then requires paused_calendar_links set to restore or revoke. */
            paused_calendar_links?: number;
            /** @description Resolved boolean switches (including default-Off cohort opt-in switches github_app, github_webhooks, github_reconciliation, github_issue_delivery_v2, github_grade_suggestions, self_paced_peer_space, learner_nudges, and certificates). */
            features: {
                [key: string]: boolean;
            };
            defaults: {
                [key: string]: boolean;
            };
            overrides: {
                [key: string]: boolean;
            };
            cohort: {
                id: number;
                name: string;
            } | null;
            /** @enum {unknown} */
            public_catalog_mode: "automatic" | "always" | "hidden";
            review_response_time?: string | null;
            review_response_time_default?: string;
            review_response_time_override?: string | null;
            attendance_absence_threshold?: number | null;
            attendance_absence_threshold_default?: number;
            attendance_lates_per_absence?: number | null;
            attendance_notify_observers?: boolean;
            attendance_inherited?: boolean;
            review_offer?: components["schemas"]["ReviewOffer"];
            course_review_work_marked?: boolean;
            course_review_work_block?: components["schemas"]["CourseReviewWorkBlockSummary"] | null;
        };
        ContentReportsResponse: {
            content_reports: components["schemas"]["ContentReport"][];
            meta: components["schemas"]["PaginationMeta"];
            /** @description The person a user_id filter names. Sent when the list is filtered. */
            person?: {
                id: number;
                full_name: string;
            };
        };
        ContentReportResponse: {
            content_report: components["schemas"]["ContentReport"];
        };
        DataDeletionRequestsResponse: {
            data_deletion_requests: components["schemas"]["DataDeletionRequest"][];
        };
        DataDeletionRequestResponse: {
            data_deletion_request: components["schemas"]["DataDeletionRequest"];
        };
        BlockedUsersResponse: {
            blocked_users: components["schemas"]["BlockedUser"][];
        };
        BlockedUserResponse: {
            blocked_user: components["schemas"]["BlockedUser"];
        };
        ApiError: {
            error: string;
            /** @description Included for machine-readable access denial or feature failures. */
            code?: string;
            /** @description Included with code confirm_watch_reset: the blocks whose student watch progress the save would reset. */
            block_ids?: number[];
            /** @description Included for feature_disabled. */
            feature?: string;
            /** @description Included with code forbidden_scope: the missing agent token scope. */
            scope?: string;
            /** @description Included when community terms acceptance is required. */
            community_policy?: components["schemas"]["CommunityPolicy"];
            /** @description Included with code observer_acknowledgement_required. */
            observer_acknowledgement?: components["schemas"]["ObserverAcknowledgement"];
            /** @description Included with code impact_changed: the impact the move would have now. */
            impact?: components["schemas"]["LessonMoveImpact"];
            completion_impact?: components["schemas"]["LessonCompletionImpact"];
            /** @description Included with code school_selection_required: the signed-in account's own active memberships in enabled schools. */
            schools?: components["schemas"]["SelectableSchool"][];
            /** @description Included as true with code account_not_authorized when the email isn't on file and course sign-up is closed. */
            signup_closed?: boolean;
            /** @description Human-readable maintenance notice when error is maintenance. */
            message?: string;
            /** @description Recommended seconds before retrying during maintenance. */
            retry_after?: number;
            /**
             * Format: date-time
             * @description Optional ISO-8601 timestamp when scheduled maintenance is expected to end.
             */
            ends_at?: string | null;
            /** @description Included when a cohort opt-in precondition rejects an update. */
            reasons?: string[];
            /** @description Included when a cohort opt-in precondition returns structured blocking items. */
            blocks?: {
                [key: string]: unknown;
            }[];
        };
        ApiValidationError: {
            errors: string[];
            /** @description Included by submission validation when field-level errors are available. */
            field_errors?: {
                [key: string]: string[];
            };
        };
        ApiRequestError: components["schemas"]["ApiError"] | components["schemas"]["ApiValidationError"];
        SchoolSendHold: {
            id: number;
            /** @enum {unknown} */
            reason: "email_budget" | "push_budget" | "announcement_budget" | "complaint_rate" | "bounce_rate";
            reason_label: string;
            /** @description The sentence staff see wherever a send is refused. */
            message: string;
            created_at: string;
            released_at: string | null;
            released_by_name: string | null;
            release_note: string | null;
        };
        CohortEmailSettings: {
            enabled: boolean;
            reply_to_configured: boolean;
            can_enable: boolean;
            sender_ready: boolean;
            defaults?: components["schemas"]["CohortEmailSchoolDefaults"];
            /**
             * Format: email
             * @description An existing school support address offered to the platform owner for confirmation.
             */
            suggested_support_email?: string;
        };
        CohortEmailSettingsUpdate: {
            /** @description Only the platform owner can turn on cohort email. */
            enabled?: boolean;
            defaults?: {
                roles?: {
                    [key: string]: {
                        label: string;
                        title?: string;
                    };
                };
                field_alias_bindings?: {
                    [key: string]: string | null;
                };
            };
            /**
             * Format: email
             * @description Reply-To address confirmed by the platform owner.
             */
            cohort_email_reply_to?: string;
        };
        CohortEmailSchoolDefaults: {
            roles: {
                [key: string]: {
                    label: string;
                    title?: string;
                };
            };
            field_alias_bindings: {
                [key: string]: string;
            };
        };
        CohortEmailTemplateIssue: {
            path: string;
            code: string;
            message: string;
        };
        CohortEmailTemplateValidation: {
            validation_errors: components["schemas"]["CohortEmailTemplateIssue"][];
            warnings: components["schemas"]["CohortEmailTemplateIssue"][];
        };
        CohortEmailTemplateRules: {
            trigger: {
                /** @enum {string} */
                kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued";
                /** @enum {string} */
                anchor?: "cohort_start" | "cohort_end" | "phase_start" | "phase_end";
                phase_key?: string;
                offset_days?: number;
                /** @enum {string} */
                weekday?: "monday" | "tuesday" | "wednesday" | "thursday" | "friday" | "saturday" | "sunday";
                week?: number;
                /** @enum {string} */
                event?: "purchase_fulfillment" | "first_course_open";
            };
            signer_role_key: string;
            /** @enum {string} */
            category: "required_logistics" | "optional";
            variants: {
                key: string;
                /** @enum {string} */
                progress_filter: "not_started" | "started";
                enabled: boolean;
                /** @enum {string} */
                category: "required_logistics" | "optional";
                subject: string;
                body: string;
            }[];
            audience: {
                students: boolean;
                staff: boolean;
                include_pending_students: boolean;
                /** @enum {string} */
                progress_filter?: "not_started" | "started" | "below_threshold";
                threshold_percent?: number;
            };
            progress_scope: {
                /** @enum {string} */
                kind: "cohort" | "phase";
                phase_key?: string;
            };
            /** @enum {string} */
            late_joiner_policy: "skip" | "catch_up";
            validity: {
                /** @enum {string} */
                kind: "first_eligible_day" | "date_offset" | "phase_week_end";
                /** @enum {string} */
                anchor?: "cohort_start" | "cohort_end" | "phase_start" | "phase_end";
                phase_key?: string;
                offset_days?: number;
                week?: number;
            };
            fields: {
                [key: string]: string;
            };
            recipient_local_send_window: boolean;
        };
        CohortEmailTemplateInput: {
            name: string;
            subject: string;
            body: string;
            template_key?: string;
            /** @description Required when saving a revision to an existing template key. Use the version loaded into the editor. */
            base_version?: number;
            cohort_id?: number;
            /** @description Unspecified top-level rules use template defaults. Keys and values follow CohortEmailTemplateRules. */
            rules?: {
                [key: string]: unknown;
            };
            validate_only?: boolean;
        };
        CohortEmailTemplateCreateRequest: {
            cohort_email_template: components["schemas"]["CohortEmailTemplateInput"];
        };
        CohortEmailTemplateVersion: {
            id: number;
            template_key: string;
            version: number;
            name: string;
            subject: string;
            body: string;
            rules: components["schemas"]["CohortEmailTemplateRules"];
            cohort_id: number | null;
            /** Format: date-time */
            archived_at: string | null;
            /** Format: date-time */
            created_at: string;
            validation_errors: components["schemas"]["CohortEmailTemplateIssue"][];
            warnings: components["schemas"]["CohortEmailTemplateIssue"][];
        };
        CohortEmailTemplateLibrary: {
            templates: components["schemas"]["CohortEmailTemplateVersion"][];
            school_defaults: components["schemas"]["CohortEmailSchoolDefaults"];
            merge_field_catalog: {
                key: string;
                label: string;
            }[];
        };
        SchoolSending: {
            /** @description True when the school is in ACTIVE_SCHOOL_SLUGS. Otherwise sends are counted but never refused. */
            enforced: boolean;
            hold: components["schemas"]["SchoolSendHold"] | null;
            budgets: {
                /** @enum {unknown} */
                channel: "email" | "push" | "announcements";
                used: number;
                limit: number;
            }[];
            failures: {
                /** @enum {unknown} */
                channel: "email" | "push" | "message_fanout" | "scheduled_task" | "github";
                count: number;
                threshold: number;
            }[];
            recent_holds: components["schemas"]["SchoolSendHold"][];
            recent_alerts: {
                id: number;
                kind: string;
                title: string;
                count: number;
                threshold: number;
                created_at: string;
            }[];
        };
        SchoolSendingConflict: {
            error: string;
            school_sending: components["schemas"]["SchoolSending"];
        };
        SchoolSendingResponse: {
            school_sending: components["schemas"]["SchoolSending"];
        };
        ApiRateLimitError: {
            error: string;
            retry_after: number;
            code?: string;
            /** Format: date-time */
            resets_at?: string;
            throttle_scope?: string;
        };
        /** @description Rails exception middleware returns {status:404,error:"Not Found"} in production. Detailed exception responses additionally include exception/traces. Without a JSON Accept header Rails may return an empty body; shared error validation applies only to JSON responses. */
        RailsNotFoundError: {
            /** @constant */
            status: 404;
            error: string;
            exception?: string;
            traces?: {
                [key: string]: Record<string, never>[];
            };
        };
        ApiNotFoundError: components["schemas"]["ApiRequestError"] | components["schemas"]["RailsNotFoundError"];
        ChannelShowResponse: {
            channel: components["schemas"]["ChannelSummary"];
            messages: components["schemas"]["ChannelMessage"][];
            pinned_messages: components["schemas"]["ChannelMessage"][];
            meta: components["schemas"]["MessageWindowMeta"];
        };
        DirectConversationShowResponse: {
            direct_conversation: components["schemas"]["DirectConversationSummary"];
            messages: components["schemas"]["ChannelMessage"][];
            pinned_messages: components["schemas"]["ChannelMessage"][];
            meta: components["schemas"]["MessageWindowMeta"];
        };
        /** @description Legacy voice-specific limit does not send retry_after or Retry-After. */
        VoiceRateLimitError: {
            /** @constant */
            error: "Too many voice requests. Wait a few minutes and try again.";
        };
        ApiTooManyRequestsError: components["schemas"]["ApiRateLimitError"] | components["schemas"]["VoiceRateLimitError"];
        MessageDestination: {
            message_id: number;
            thread_root_id: number;
            channel_id: number | null;
            direct_conversation_id: number | null;
            workspace_id: number;
        };
        AgentPostingToken: {
            id: number;
            name: string;
            scope: string;
            scopes: ("read" | "messages:write" | "grading:write")[];
            /** @enum {unknown} */
            status: "active" | "expired" | "revoked";
            token_hint: string;
            created_at: string;
            last_used_at: string | null;
            expires_at: string | null;
            revoked_at: string | null;
        };
        AgentPostingTokensResponse: {
            agent_posting_tokens: components["schemas"]["AgentPostingToken"][];
        };
        AgentPostingTokenResponse: {
            agent_posting_token: components["schemas"]["AgentPostingToken"];
        };
        AgentPostingTokenCreatedResponse: {
            agent_posting_token: components["schemas"]["AgentPostingToken"];
            token: string;
        };
        /** @description Learner work recorded against one block. Any non-zero count protects the block from deletion and type changes. */
        BlockLearnerActivity: {
            content_block_id: number;
            submissions: number;
            /** @description Progress rows past not started or holding watch time. */
            progress: number;
            /** @description Learners with watch time on this block. */
            watched: number;
            check_attempts: number;
        };
        LessonEditorContext: {
            curriculum: {
                id: number;
                name: string;
            };
            course_review_work_block?: components["schemas"]["CourseReviewWorkBlockSummary"] | null;
            module: {
                id: number;
                name: string;
                /** @description Days this module's schedule allows, through one week past its last lesson. */
                release_days: {
                    release_day: number;
                    week: number;
                    /** @enum {string} */
                    day_name: "Monday" | "Tuesday" | "Wednesday" | "Thursday" | "Friday" | "Saturday" | "Sunday";
                }[];
            };
            /** @description Cohorts on this lesson’s curriculum that the viewer can see (admins: all; instructors: the cohorts they teach). */
            used_in: {
                id: number;
                name: string;
                /** @enum {string} */
                status: "upcoming" | "active" | "completed" | "archived";
                /** Format: date */
                start_date: string | null;
            }[];
            /** @description Cohorts on the same curriculum the viewer doesn’t teach, as a number and never named. Always 0 for admins, who see every cohort. */
            other_cohorts_count: number;
            /** @description Whether the school configured GitHub grade suggestions for cohort opt-in. */
            github_grade_suggestions_configured?: boolean;
            /** @description Attempts in the cohorts listed in used_in. */
            submissions_count: number;
            /** @description Latest attempts without a grade in the cohorts listed in used_in. */
            waiting_count: number;
            /** @description Open help on the lesson or its exercises in the cohorts listed in used_in. */
            open_help_count: number;
        };
        LessonBlockEditorResponse: {
            lesson: components["schemas"]["LessonDetail"];
            block_activity: components["schemas"]["BlockLearnerActivity"][];
            context: components["schemas"]["LessonEditorContext"];
            access: components["schemas"]["LessonEditAccess"];
            completion_impact: components["schemas"]["LessonCompletionImpact"];
        };
        /** @description One block, in the order students see it. Existing blocks send `id`; new ones send a `client_id` that alignments can reference. */
        LessonBlockInput: {
            id?: number;
            client_id?: string;
            /** @enum {string} */
            block_type: "video" | "text" | "exercise" | "code_challenge" | "checkpoint" | "recording";
            title?: string | null;
            /** @description Markdown (or legacy HTML, kept as stored). */
            body?: string | null;
            solution?: string | null;
            filename?: string | null;
            /** Format: uri */
            video_url?: string | null;
            /** @enum {string|null} */
            submission_type?: "manual_complete" | "text_submission" | "prework_github_sync" | "repo_url_submission" | "repo_and_live_url_submission" | null;
            /** @description Exercise submission settings. `runner` (optional) configures the in-browser code runner on a text submission: `enabled` (boolean), `language` (`ruby` or `javascript`), `starter_code` (string, at most 20,000 characters) and `checks` (at most 20 `{ id, name, code }` objects with unique non-blank ids of at most 64 characters, names of at most 120 and code of at most 10,000); a null or empty `starter_code` or `checks` clears it. Checks run in browsers, never on the server: the student's, and the instructor's, which always runs these against the saved submission text. Other keys are kept as sent. */
            submission_config?: {
                [key: string]: unknown;
            };
            /** @description New blocks only (duplicates). */
            metadata?: {
                [key: string]: unknown;
            };
            /**
             * @description Exercise and code_challenge blocks only. Defaults to `not_set`.
             * @enum {string|null}
             */
            study_helper_setting?: "not_set" | "hints_on" | "no_ai_help" | null;
            rubric_id?: number | null;
            s3_video_key?: string | null;
            s3_video_content_type?: string | null;
            s3_video_size?: number | null;
            video_segments?: {
                label?: string;
                start_seconds?: number;
                end_seconds?: number;
                required?: boolean;
            }[];
            knowledge_check?: null | {
                prompt: string;
                options: string[];
                correct_option: number;
                explanation: string;
                learning_objective_id?: number | null;
            };
        };
        LessonBlockEditorInput: {
            lesson: {
                /** @description The lesson's updated_at from the last read. A different value returns 409 stale_editor. */
                base_updated_at: string;
                /** @enum {string} */
                video_layout?: "stacked" | "playlist" | "steps";
                title?: string;
                required?: boolean;
                /** @description Must fall on one of the module's scheduled days. */
                release_day?: number;
                blocks: components["schemas"]["LessonBlockInput"][];
                /** @description Every existing block must be in blocks or here. Blocks with learner work can't be removed. */
                removed_block_ids?: number[];
                /** @description Blocks whose hosted video is replaced although learners have watch time; their watch time resets. */
                confirm_watch_reset_block_ids?: number[];
                alignments?: {
                    learning_objective_id: number;
                    content_block_id?: number | null;
                    block_client_id?: string;
                }[];
                confirm_reopen_completed_count?: number;
            };
        };
        CurriculumSummary: {
            id: number;
            name: string;
            description: string | null;
            total_weeks: number | null;
            /** @enum {string} */
            status: "draft" | "active" | "archived";
            /**
             * @description How this curriculum's work is graded: A / B / C / Redo (`letter_abc_redo`, every curriculum made before scales existed) or Pass / Redo (`pass_redo`).
             * @enum {string}
             */
            grading_scale: "letter_abc_redo" | "pass_redo";
            updated_at: string;
            modules_count: number;
            archive_blocked: boolean;
            live_checkout_offerings: {
                id: number;
                name: string;
            }[];
            active_self_paced_learners: boolean;
            /** @description Number of cohorts using this curriculum across all staff scopes; no cohort identities are exposed. */
            cohorts_count?: number;
            /** @description Distinct delivery modes across all cohorts using this curriculum. */
            course_delivery_modes?: ("program" | "self_paced")[];
        };
        CurriculumDetail: {
            id: number;
            name: string;
            description: string | null;
            total_weeks: number | null;
            /** @enum {string} */
            status: "draft" | "active" | "archived";
            /**
             * @description How this curriculum's work is graded: A / B / C / Redo (`letter_abc_redo`, every curriculum made before scales existed) or Pass / Redo (`pass_redo`).
             * @enum {string}
             */
            grading_scale: "letter_abc_redo" | "pass_redo";
            updated_at: string;
            modules_count: number;
            /** @description Included on curriculum show, omitted on create/update. */
            modules: components["schemas"]["CurriculumModuleDetail"][];
            archive_blocked: boolean;
            live_checkout_offerings: {
                id: number;
                name: string;
            }[];
            active_self_paced_learners: boolean;
            editing?: components["schemas"]["LessonEditAccess"];
        };
        LessonSummary: {
            id: number;
            title: string;
            lesson_type: string;
            position: number;
            release_day: number;
            required: boolean;
            requires_submission: boolean;
            submission_type: string;
            content_blocks_count: number;
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
            archived_at: string | null;
            updated_at: string;
            published?: boolean;
        };
        ModuleSummary: {
            id: number;
            curriculum_id: number;
            name: string;
            module_type: string;
            description: string | null;
            position: number;
            total_days: number | null;
            day_offset: number;
            schedule_days: string;
            updated_at: string;
            scheduled_day_names: string[];
            week_count: number;
            lessons_count: number;
            /** @description Present in staff module responses. */
            archived_lessons_count?: number;
            /** @description Staff responses provide this field; student responses omit it. */
            submissions_count?: number;
            /** @description Staff responses provide this field; student responses omit it. */
            deletion_blocked?: boolean;
        };
        ModuleDetail: {
            id: number;
            curriculum_id: number;
            name: string;
            module_type: string;
            description: string | null;
            position: number;
            total_days: number | null;
            day_offset: number;
            schedule_days: string;
            updated_at: string;
            scheduled_day_names: string[];
            week_count: number;
            lessons_count: number;
            /** @description Present in staff module responses. */
            archived_lessons_count?: number;
            /** @description Present in staff module responses. */
            draft_lessons_count?: number;
            /** @description Included on module show, omitted on create/update. */
            lessons: {
                id: number;
                title: string;
                lesson_type: string;
                position: number;
                release_day: number;
                required: boolean;
                published?: boolean;
                /** @description Present in student module show. */
                available?: boolean;
                /** @description Present in student module show. */
                unlock_date?: string | null;
                /** @description Present in student module show. */
                content_blocks_count?: number;
                /** @description Present in staff module show. */
                content_blocks?: components["schemas"]["ModuleEditorBlock"][];
                /** @description Present in staff module show. */
                archived_at?: string | null;
                /** @description Present in staff module show. */
                updated_at?: string;
                /** @description Present in staff module show. */
                requires_submission?: boolean;
                /** @description Present in staff module show. */
                submission_type?: string;
            }[];
            /** @description Staff responses provide this field; student responses omit it. */
            submissions_count?: number;
            /** @description Staff responses provide this field; student responses omit it. */
            deletion_blocked?: boolean;
        };
        CurriculaListResponse: {
            curricula: components["schemas"]["CurriculumSummary"][];
        };
        CurriculumResponse: {
            curriculum: components["schemas"]["CurriculumDetail"];
        };
        ModuleResponse: {
            module: components["schemas"]["ModuleDetail"];
        };
        AttentionAction: {
            label: string;
            web_path: string;
            native_path: string;
            web_handoff: boolean;
            enrollment_id: number;
        };
        AttentionReason: {
            code: string;
            label: string;
            source_type: string;
            source_ids: number[];
            since: string | null;
            action: components["schemas"]["AttentionAction"];
        };
        StaffAttention: {
            generated_at: string;
            students: components["schemas"]["SupportQueueStudent"][];
            summary: {
                student_count: number;
                checked_enrollment_count: number;
                ungraded_count: number;
                redo_count: number;
                reason_counts: {
                    [key: string]: number;
                };
            };
        };
        SupportQueueStudent: {
            needs_attention: boolean;
            reasons: components["schemas"]["AttentionReason"][];
            next_action: components["schemas"]["AttentionAction"] | null;
            /** @description The learner’s status in a few words: the top attention reason ("Needs help", "Going quiet", ...), "On track", or the enrollment state when not active. */
            status_label: string;
            released_blocks: number;
            released_unfinished_blocks: number;
            enrollment_id: number;
            user_id: number;
            cohort_id: number;
            full_name: string;
            email: string;
            cohort_name: string;
            progress_percentage: number;
            completed_blocks: number;
            total_blocks: number;
            /** @description Lessons with every step handed in (LearnerProgress); a lesson with no steps is not counted. */
            completed_lessons: number;
            /** @description Lessons counted toward progress: required ones under a personal plan, otherwise every assigned lesson with steps. */
            total_lessons: number;
            last_activity_at: string | null;
            help_request_count: number;
            urgent_help_count: number;
            redo_count: number;
            ungraded_count: number;
            inactive: boolean;
            active_intervention_id: number | null;
            intervention_status: components["schemas"]["InterventionStatus"] | null;
            follow_up_due: boolean;
            recovery_plan_id: number | null;
            recovery_check_in_due: boolean;
            priority: number;
            invited_at: string | null;
            joined_at: string | null;
            last_sign_in_at: string | null;
            last_seen_at: string | null;
            github_username: string | null;
            invite_state: string;
            invite_delivery_status: string;
            status: string;
            enrollment_status: string;
            assigned_module_count: number;
            blocks_this_week: number;
            submissions_this_week: number;
            next_review_submission_id?: number | null;
            active_intervention_count?: number;
        };
        InterventionStatus: "open" | "contacted" | "waiting_on_student" | "monitoring" | "resolved" | "canceled";
        CohortOfficeHoursResponse: {
            office_hours: {
                id: number;
                cohort_id: number;
                title: string;
                description: string | null;
                starts_at: string;
                ends_at: string;
                /** @description Omitted for observers. */
                meeting_url?: string;
                timezone: string;
                recurrence: string;
                event_kind: string;
                active: boolean;
                occurrences: components["schemas"]["CohortOfficeHourOccurrence"][];
                /** @description Omitted for observers. */
                created_by?: {
                    id: number;
                    full_name: string;
                    email: string;
                } | null;
                /** @description Latest occurrence within the attendance window, included for teachers when attendance is enabled. */
                attendance_occurrence?: components["schemas"]["AttendanceOccurrence"] & {
                    recorded: boolean;
                };
            }[];
            upcoming: components["schemas"]["CohortOfficeHourOccurrence"][];
        };
        CohortOfficeHourOccurrence: {
            office_hour_id: number;
            title: string;
            description: string | null;
            starts_at: string;
            ends_at: string;
            /** @description Omitted for observers. */
            meeting_url?: string;
            timezone: string;
            recurrence: "once" | "weekly";
            event_kind: "office_hours" | "live_class";
        };
        OfficeHourOccurrence: {
            office_hour_id: number;
            title: string;
            description: string | null;
            starts_at: string;
            ends_at: string;
            meeting_url: string;
            timezone: string;
            recurrence: "once" | "weekly";
            event_kind: "office_hours" | "live_class";
            /** @description Shown for office hours in a small class that has configured durations or a review target. */
            optional_check_in?: boolean;
        };
        PersonalPlanLesson: {
            lesson_id: number;
            module_id: number;
            title: string;
            required: boolean;
            available: boolean;
            completed: boolean;
            review_status: "awaiting_review" | "redo_requested" | "reviewed" | null;
            learner_status: components["schemas"]["LearnerLessonStatus"];
            submitted_without_review?: boolean;
        };
        PersonalLearningPlan: {
            submission_deadlines: components["schemas"]["PersonalLearningPlanSubmissionDeadlinesItem"][];
            title: string;
            description: string | null;
            target_date: string | null;
            next_check_in_on: string | null;
            updated_at: string;
            required_count: number;
            completed_count: number;
            awaiting_review_count: number;
            milestones: components["schemas"]["PersonalLearningPlanMilestonesItem"][];
            next_lesson: components["schemas"]["PersonalPlanLesson"] | null;
            requirement_changes: components["schemas"]["PersonalLearningPlanRequirementChangesItem"][];
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
        };
        WeeklyPlanLessonItem: {
            id: string;
            /** @constant */
            kind: "lesson";
            lesson_id: number;
            module_id: number;
            title: string;
            module_title: string;
            lesson_type: string;
            required: boolean;
            scheduled_for: string;
            carried_forward: boolean;
            state: "completed" | "open" | "upcoming" | "closed";
            review_status: "awaiting_review" | "redo_requested" | "reviewed" | null;
            submission_close_at: string | null;
            submissions_closed: boolean;
            learner_status: components["schemas"]["LearnerLessonStatus"];
            submitted_without_review?: boolean;
        };
        WeeklyPlan: {
            /** @description Included when the learner has an accessible enrollment; personal_plan can be null. */
            personal_plan?: components["schemas"]["PersonalLearningPlan"] | null;
            enrolled: boolean;
            /** @description Included for alumni or self-paced library plans. */
            mode?: "weekly" | "library";
            /**
             * @description Present for self-paced plans.
             * @constant
             */
            plan_kind?: "self_paced";
            /** @description Included when the learner has an accessible enrollment. */
            capabilities?: components["schemas"]["LearnerCapabilities"];
            /** @description Present for self-paced plans. */
            course_overview?: {
                course_name: string;
                next_lesson: {
                    lesson_id: number;
                    title: string;
                    module_id: number;
                    /** @description Included when projected from a personal learning plan. */
                    required?: boolean;
                    /** @description Included when projected from a personal learning plan. */
                    available?: boolean;
                    /** @description Included when projected from a personal learning plan. */
                    completed?: boolean;
                    /** @description Included when projected from a personal learning plan. */
                    review_status?: "awaiting_review" | "redo_requested" | "reviewed" | null;
                    /** @description Included when projected from a personal learning plan. */
                    learner_status?: components["schemas"]["LearnerLessonStatus"];
                    submitted_without_review?: boolean;
                } | null;
            };
            /** @description Included when the learner has an accessible enrollment. */
            cohort?: {
                id: number;
                name: string;
            };
            /** @description Present for scheduled weekly plans. */
            week_number?: number;
            /** @description Present for scheduled weekly plans. */
            starts_on?: string;
            /** @description Present for scheduled weekly plans. */
            ends_on?: string;
            timezone: string;
            /** @description Included when the learner has an accessible enrollment. */
            generated_at?: string;
            /** @description Present for scheduled weekly plans. */
            summary?: {
                required_count: number;
                required_completed_count: number;
                open_redo_count: number;
                optional_count: number;
            };
            /** @description Included for alumni or self-paced library plans. */
            library_summary?: {
                module_count: number;
                lesson_count: number;
                recording_count: number;
            };
            /** @description Present for scheduled weekly plans. */
            required?: components["schemas"]["WeeklyPlanLessonItem"][];
            /** @description Present for scheduled weekly plans. */
            optional?: components["schemas"]["WeeklyPlanLessonItem"][];
            /** @description Included for scheduled weekly and self-paced plans. */
            redos?: components["schemas"]["WeeklyPlanRedosItem"][];
            /** @description Included when the learner has an accessible enrollment. */
            events?: components["schemas"]["WeeklyPlanEventsItem"][];
            /** @description Present for scheduled weekly plans. */
            upcoming_unlocks?: components["schemas"]["WeeklyPlanUpcomingUnlocksItem"][];
            /** @description Included when the learner has an accessible enrollment. */
            recording_catch_up?: components["schemas"]["WeeklyPlanRecordingCatchUpItem"][];
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
        };
        WeeklyPlanResponse: {
            weekly_plan: components["schemas"]["WeeklyPlan"];
        };
        LearnerPaceSummary: {
            behind: boolean;
            weeks_behind: number;
            overdue_count: number;
        } | null;
        DashboardData: {
            /** @description Present for enrolled student dashboards. */
            enrollment_status?: string;
            /** @description Present for enrolled student dashboards. */
            paused_since?: string | null;
            /** @description Present for enrolled student dashboards. */
            support_instructor_id?: number | null;
            /** @description Present for enrolled student dashboards; personal_plan can be null. */
            personal_plan?: components["schemas"]["PersonalLearningPlan"] | null;
            /** @description Active enrollment pace keyed by enrollment ID. Only included on staff dashboards requested with include_student_pace. A null entry means the learner has not joined or has no pace target. */
            student_paces?: {
                [key: string]: components["schemas"]["LearnerPaceSummary"];
            };
            /** @description Present for staff dashboards. */
            attention?: components["schemas"]["StaffAttention"];
            /** @description Present for students without an accessible enrollment. */
            catalog_enabled?: boolean;
            /** @description Present for students without an accessible enrollment. */
            pending_purchases?: components["schemas"]["DashboardDataPendingPurchasesItem"][];
            /** @description Present for enrolled student dashboards. */
            capabilities?: components["schemas"]["LearnerCapabilities"];
            /** @description Present for student dashboards. */
            enrolled?: boolean;
            /** @description Present for enrolled student dashboards. */
            private_meetings_enabled?: boolean;
            /** @description Present for enrolled student dashboards; true when the learner has a confirmed private meeting whose ends_at is in the future. */
            has_upcoming_private_meeting?: boolean;
            /** @description Present for enrolled student dashboards. */
            course_access?: {
                course_delivery: "program" | "guided" | "self_paced";
                access_expires_at: string | null;
                support_expires_at: string | null;
                support_weeks?: number;
            };
            user: components["schemas"]["DashboardUser"];
            cohort?: {
                id: number;
                name: string;
                /** @description Included for the applicable student or staff dashboard context. */
                cohort_type?: string;
                start_date: string;
                status: string;
                announcements?: components["schemas"]["DashboardAnnouncement"][];
                /** @description Included for the applicable student or staff dashboard context. */
                unread_notifications_count?: number;
                /** @description Included for the applicable student or staff dashboard context. */
                features?: {
                    [key: string]: boolean;
                };
                /** @description Included for the applicable student or staff dashboard context. */
                requires_github?: boolean;
                /** @description Included for the applicable student or staff dashboard context. */
                enrolled_count?: number;
                /** @description Included for the applicable student or staff dashboard context. */
                active_count?: number;
                /** @description Included for the applicable student or staff dashboard context. */
                students_without_modules_count?: number;
            };
            /** @description Present for enrolled student dashboards. */
            overall_progress?: {
                completed: number;
                total: number;
                percentage: number;
                /** @description Lessons with every step handed in (LearnerProgress); a lesson with no steps is not counted. */
                completed_lessons: number;
                /** @description Lessons counted toward progress: required ones under a personal plan, otherwise every assigned lesson with steps. */
                total_lessons: number;
            };
            /** @description Present for enrolled student dashboards. */
            modules?: components["schemas"]["StudentDashboardModule"][];
            /** @description Present for enrolled student dashboards. */
            continue_lesson?: {
                id: number;
                title: string;
            } | null;
            /** @description Present for enrolled student dashboards. */
            action_items?: components["schemas"]["DashboardDataActionItemsItem"][];
            /** @description Present for enrolled student dashboards. */
            resources?: components["schemas"]["DashboardDataResourcesItem"][];
            /** @description Present for enrolled student dashboards. */
            office_hours?: components["schemas"]["OfficeHourOccurrence"][];
            /** @description Staff dashboards only. */
            cohorts?: components["schemas"]["StaffCohortDashboard"][];
            /** @description Staff dashboard with a primary cohort. */
            students?: components["schemas"]["SupportQueueStudent"][];
            /** @description Staff dashboard with a primary cohort. */
            ungraded_count?: number;
            /** @description Enrolled student dashboards only. */
            recently_graded?: components["schemas"]["DashboardDataRecentlyGradedItem"][];
            /** @description Staff-only ranked action inbox. */
            today?: components["schemas"]["InstructorToday"];
            start_here?: boolean;
            review_response_time?: string;
            /** @description Present for enrolled student dashboards only when the cohort's student_experience_v2 switch is explicitly on. */
            student_today?: components["schemas"]["StudentToday"];
            /** @description Legacy dashboard completion summary for courses using certificates. */
            course_completion?: components["schemas"]["CourseCompletionResponse"];
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
        };
        InviteState: "not_sent" | "queued" | "sent" | "failed" | "expired" | "accepted";
        UserEnrollment: {
            /** @description Included with users index enrollments. */
            cohort_status?: string;
            /** @description Included with users index enrollments. */
            access_expires_at?: string | null;
            id: number;
            cohort_id: number;
            cohort_name: string;
            status: string;
            enrolled_at: string | null;
            completed_at: string | null;
        };
        UserListItem: {
            last_sign_in_at: string | null;
            last_seen_at: string | null;
            archived_at: string | null;
            invite_pending: boolean;
            invite_delivery_status: "not_sent" | "queued" | "sent" | "failed" | "accepted";
            invite_state: components["schemas"]["InviteState"];
            invite_sent_at: string | null;
            invite_expires_at: string | null;
            invite_last_error: string | null;
            created_at: string;
            /** @description Included on users index only when include_enrollments is requested. */
            enrollments?: components["schemas"]["UserEnrollment"][];
            id: number;
            email: string;
            first_name: string | null;
            last_name: string | null;
            full_name: string;
            role: string;
            github_username: string | null;
            avatar_url: string | null;
            handle: string | null;
            /** @enum {string} */
            membership_state?: "pending" | "active" | "paused" | "revoked";
        };
        UsersListResponse: {
            users: components["schemas"]["UserListItem"][];
            /** @description Present when pagination is requested. */
            meta?: {
                page: number;
                per_page: number;
                total_count: number;
                total_pages: number;
                has_next_page: boolean;
                has_prev_page: boolean;
            };
        };
        UserDetailResponse: {
            user: components["schemas"]["UserListItem"];
            enrollments: components["schemas"]["UserEnrollment"][];
        };
        UserUpdateResponse: {
            user: components["schemas"]["UserListItem"];
            /** @description A verified GitHub username change was skipped; reconnect GitHub to change the identity. */
            warnings?: string[];
        };
        ModulesResponse: {
            modules: components["schemas"]["ModuleSummary"][];
        };
        StudentDashboardLesson: {
            id: number;
            title: string;
            lesson_type: string;
            added_at: string;
            release_day: number;
            required: boolean;
            available: boolean;
            unlock_date: string | null;
            completed: boolean;
            review_status: "awaiting_review" | "redo_requested" | "reviewed" | null;
            total_blocks: number;
            completed_blocks: number;
            submission_window: components["schemas"]["SubmissionWindowStatus"];
            learner_status: components["schemas"]["LearnerLessonStatus"];
            kind: components["schemas"]["LessonKind"];
            submitted_without_review?: boolean;
        };
        StudentDashboardModule: {
            id: number;
            name: string;
            module_type: string;
            position: number;
            progress_percentage: number;
            completed_blocks: number;
            total_blocks: number;
            /** @description Lessons with every step handed in (LearnerProgress); a lesson with no steps is not counted. */
            completed_lessons: number;
            /** @description Lessons counted toward progress: required ones under a personal plan, otherwise every assigned lesson with steps. */
            total_lessons: number;
            assigned: boolean;
            unlocked: boolean;
            available: boolean;
            unlock_date: string | null;
            lessons: components["schemas"]["StudentDashboardLesson"][];
        };
        DashboardAnnouncement: {
            unread: boolean;
            id: number;
            title: string;
            body: string;
            pinned: boolean;
            published_at: string | null;
            cohort_id: number | null;
            cohort_name: string | null;
            read_at: string | null;
            author: {
                id: number;
                full_name: string;
                email: string;
            };
        };
        StaffCohortDashboard: {
            cohort: components["schemas"]["StaffDashboardCohort"];
            students: components["schemas"]["SupportQueueStudent"][];
            ungraded_count: number;
        };
        DashboardResponse: {
            dashboard: components["schemas"]["DashboardData"];
        };
        CurriculumModuleDetail: {
            id: number;
            curriculum_id: number;
            name: string;
            module_type: string;
            description: string | null;
            position: number;
            total_days: number | null;
            day_offset: number;
            schedule_days: string;
            updated_at: string;
            scheduled_day_names: string[];
            week_count: number;
            lessons_count: number;
            archived_lessons_count: number;
            lessons: components["schemas"]["LessonSummary"][];
            submissions_count: number;
            deletion_blocked: boolean;
            draft_lessons_count?: number;
        };
        ModuleEditorBlock: {
            id: number;
            block_type: string;
            position: number;
            title: null | string;
            body: null | string;
            video_url: null | string;
            filename: null | string;
            submission_type: null | string;
            submission_type_explicit: null | string;
            /** @description Exercise submission settings. `runner` (optional) configures the in-browser code runner on a text submission: `enabled` (boolean), `language` (`ruby` or `javascript`), `starter_code` (string, at most 20,000 characters) and `checks` (at most 20 `{ id, name, code }` objects with unique non-blank ids of at most 64 characters, names of at most 120 and code of at most 10,000); a null or empty `starter_code` or `checks` clears it. Checks run in browsers, never on the server: the student's, and the instructor's, which always runs these against the saved submission text. Other keys are kept as sent. */
            submission_config: {
                [key: string]: unknown;
            };
            metadata: {
                [key: string]: unknown;
            };
            /** @description Included for staff module show. */
            solution?: null | string;
        };
        CurriculumDetailMutation: {
            id: number;
            name: string;
            description: string | null;
            total_weeks: number | null;
            /** @enum {string} */
            status: "draft" | "active" | "archived";
            /**
             * @description How this curriculum's work is graded: A / B / C / Redo (`letter_abc_redo`, every curriculum made before scales existed) or Pass / Redo (`pass_redo`).
             * @enum {string}
             */
            grading_scale: "letter_abc_redo" | "pass_redo";
            updated_at: string;
            modules_count: number;
            archive_blocked: boolean;
            live_checkout_offerings: {
                id: number;
                name: string;
            }[];
            active_self_paced_learners: boolean;
        };
        CurriculumResponseMutation: {
            curriculum: components["schemas"]["CurriculumDetailMutation"];
        };
        ModuleDetailMutation: {
            id: number;
            curriculum_id: number;
            name: string;
            module_type: string;
            description: string | null;
            position: number;
            total_days: number | null;
            day_offset: number;
            schedule_days: string;
            updated_at: string;
            scheduled_day_names: string[];
            week_count: number;
            lessons_count: number;
            /** @description Present in staff module responses. */
            archived_lessons_count?: number;
            /** @description Staff responses provide this field; student responses omit it. */
            submissions_count?: number;
            /** @description Staff responses provide this field; student responses omit it. */
            deletion_blocked?: boolean;
        };
        ModuleResponseMutation: {
            module: components["schemas"]["ModuleDetailMutation"];
        };
        DashboardUser: {
            id: number;
            full_name: string;
            email: string;
            role: string;
            avatar_url: string | null;
            is_admin: boolean;
            is_staff: boolean;
        };
        StaffDashboardCohort: {
            id: number;
            name: string;
            start_date: string;
            status: string;
            features: {
                [key: string]: boolean;
            };
            enrolled_count: number;
            active_count: number;
            students_without_modules_count: number;
        };
        WeeklyPlanRedosItem: {
            id: string;
            /** @constant */
            kind: "redo";
            submission_id: number;
            content_block_id: number;
            lesson_id: number;
            title: string;
            lesson_title: string;
            feedback: string | null;
            state: "open" | "closed";
            submission_close_at: string | null;
        };
        WeeklyPlanEventsItem: {
            id: string;
            kind: "office_hours" | "live_class";
            office_hour_id: number;
            title: string;
            description: string | null;
            starts_at: string;
            ends_at: string;
            meeting_url: string;
            timezone: string;
            recurrence: "once" | "weekly";
            event_kind: "office_hours" | "live_class";
        };
        WeeklyPlanUpcomingUnlocksItem: {
            id: string;
            /** @constant */
            kind: "unlock";
            lesson_id: number;
            module_id: number;
            title: string;
            module_title: string;
            unlocks_on: string;
            required: boolean;
        };
        WeeklyPlanRecordingCatchUpItem: {
            id: string;
            /** @constant */
            kind: "recording";
            recording_id: number;
            cohort_id: number;
            title: string;
            recorded_on: string | null;
            progress_percentage: number;
            learning_path?: string;
            learning_label?: string;
        };
        DashboardDataPendingPurchasesItem: {
            id: number;
            cohort_id: number;
            course_name: string;
        };
        DashboardDataActionItemsItem: {
            type: string;
            submission_id: number;
            content_block_id: number;
            submission_type: string;
            cohort_id: number;
            lesson_id: number;
            lesson_title: string;
            content_block_title: string;
            feedback: string | null;
            submission_window: components["schemas"]["SubmissionWindowStatus"];
            submissions_closed: boolean;
        };
        DashboardDataResourcesItem: {
            id: number;
            title: string;
            url: string;
            category: string;
            description: string | null;
        };
        DashboardDataRecentlyGradedItem: {
            submission_id: number;
            content_block_id: number;
            cohort_id: number;
            lesson_id: number;
            lesson_title: string;
            content_block_title: string;
            grade: string;
            feedback: string | null;
            graded_at: string | null;
        };
        PersonalLearningPlanSubmissionDeadlinesItem: {
            lesson_id: number;
            title: string;
            available: boolean;
            closes_at: string | null;
            closed: boolean;
        };
        PersonalLearningPlanMilestonesItem: {
            title: string;
            due_on: string;
            required_count: number;
            completed_count: number;
            lessons: components["schemas"]["PersonalPlanLesson"][];
        };
        PersonalLearningPlanRequirementChangesItem: {
            lesson_id: number;
            title: string;
            required: boolean;
            reason: string;
        };
        LessonEditGrant: {
            cohort: {
                id: number;
                name: string;
            };
            granted_by: null | {
                id: number;
                full_name: string;
            };
            granted_at: string | null;
        };
        /** @description Whether the signed-in staff member may change this curriculum's lessons. Admins always can; an instructor can when an admin gave them editing access for every cohort that uses the curriculum (grants), otherwise reason is shared (shared_with names the other cohorts the viewer teaches; shared_with_others_count counts the rest) or no_grant. */
        LessonEditAccess: {
            can_edit: boolean;
            /** @enum {string} */
            reason: "admin" | "granted" | "shared" | "no_grant" | "not_staff";
            message: string | null;
            grants: components["schemas"]["LessonEditGrant"][];
            /** @description Sharing cohorts the viewer may see by name: every one for admins, the ones they teach for instructors. */
            shared_with: {
                id: number;
                name: string;
            }[];
            /** @description Other cohorts sharing the curriculum that the viewer doesn’t teach, as a number and never named. Always 0 for admins, who see every cohort. */
            shared_with_others_count: number;
            /** @description Cohorts this staff member can make their own copy for (Make a copy for this cohort): an instructor's granted cohorts when reason is shared; for an admin, every cohort on a curriculum that two or more cohorts use. Empty otherwise. */
            copy_cohorts: {
                id: number;
                name: string;
            }[];
            copy_of: null | components["schemas"]["CurriculumCopyOrigin"];
        };
        CohortInstructorAssignment: {
            /** @description The instructor's user id */
            id: number;
            full_name: string;
            email: string;
            can_edit_lessons: boolean;
            edit_granted_by: null | {
                id: number;
                full_name: string;
            };
            edit_granted_at: string | null;
        };
        CohortInstructorAssignmentsResponse: {
            instructors: components["schemas"]["CohortInstructorAssignment"][];
        };
        CohortInstructorAssignmentResponse: {
            instructor: components["schemas"]["CohortInstructorAssignment"];
        };
        /** @description Who would stop or start seeing the lesson because it changes module or day. A move is refused while learners_with_work_losing_access is above zero. */
        LessonMoveImpact: {
            learners_losing_access: number;
            learners_with_work_losing_access: number;
            learners_gaining_access: number;
            self_paced_learners: boolean;
        };
        LessonMovePreviewResponse: {
            impact: components["schemas"]["LessonMoveImpact"];
        };
        LessonMoveResponse: {
            lesson: components["schemas"]["LessonDetail"];
            impact: components["schemas"]["LessonMoveImpact"];
        };
        LessonMoveResult: components["schemas"]["LessonMoveResponse"] | components["schemas"]["LessonMovePreviewResponse"];
        SearchResponse: {
            groups: components["schemas"]["SearchResultGroup"][];
            /** @description True when a statement timeout stopped search; groups contain completed results. */
            partial?: boolean;
        };
        SearchResultItem: {
            id: string;
            title: string;
            snippet: string;
            destination: components["schemas"]["RecordDestination"];
        };
        SearchResultGroup: {
            type: string;
            results: components["schemas"]["SearchResultItem"][];
        };
        AccessibleCohortsResponse: {
            cohorts: components["schemas"]["AccessibleCohort"][];
        };
        AccessibleCohort: {
            id: number;
            name: string;
            curriculum_id: number;
            /** @enum {string} */
            course_delivery: "program" | "guided" | "self_paced";
            status?: string;
            cohort_type?: string;
            curriculum_name?: string;
            private_meetings_enabled?: boolean;
            /** @description True when the learner has a confirmed private meeting in this cohort whose ends_at is in the future. */
            has_upcoming_private_meeting?: boolean;
            available_features?: {
                recordings: boolean;
                resources: boolean;
            };
        };
        SetupReadinessResponse: {
            readiness: {
                curriculum_assigned: boolean;
                price_set: boolean;
                price_verified: boolean;
                support_instructor_set: boolean;
                published_content: boolean;
                cohort_active: boolean;
                purchase_terms_set?: boolean;
                catalog_copy: boolean;
                school_checkout_enabled: boolean;
                review_response_time_set?: boolean;
            };
            course_review_work_marked?: boolean;
            course_review_work_block?: components["schemas"]["CourseReviewWorkBlockSummary"] | null;
            school_checkout: {
                enabled: boolean;
                stripe_configured: boolean;
                webhook_configured: boolean;
            };
            errors: string[];
        };
        OfferingPriceVerification: {
            stripe_price_id: string;
            price_cents: number;
            /** Format: date-time */
            verified_at: string;
        };
        OfferingPriceVerificationResponse: {
            offering_price_verified: components["schemas"]["OfferingPriceVerification"];
        };
        BulkEnrollmentResponse: {
            results: {
                row: number;
                email: string;
                /** @enum {string} */
                status: "enrolled" | "already_enrolled" | "duplicate" | "error" | "previously_dropped";
                error?: string;
                invitation_status?: string | null;
                user_id?: number | null;
                enrollment_id?: number | null;
            }[];
        };
        PublicOfferingsResponse: {
            public_catalog_mode: string;
            offerings: components["schemas"]["PublicCourse"][];
        };
        /** @description Where the reported message was posted. `destination` is null when the viewing admin can't open that conversation (most direct conversations); show `label` as text then. */
        ContentReportConversation: {
            kind: "channel" | "dm";
            label: string;
            available: boolean;
            destination: components["schemas"]["RecordDestination"] | null;
        };
        SafetyBlockPerson: {
            id: number;
            full_name: string;
            email: string;
            /** @description With schools off, the global role. With schools on, the person's active role in the report's school (the selected school for blocks), or null without one. */
            role: string | null;
            archived: boolean;
        };
        SafetyUserBlock: {
            id: number;
            blocked_at: string;
            blocker: components["schemas"]["SafetyBlockPerson"];
            blocked_user: components["schemas"]["SafetyBlockPerson"];
        };
        SafetyUserBlocksResponse: {
            user_blocks: components["schemas"]["SafetyUserBlock"][];
            meta: components["schemas"]["PaginationMeta"];
            /** @description The person a user_id filter names. Sent when the list is filtered. */
            person?: {
                id: number;
                full_name: string;
            };
        };
        TeamMemberTeaching: {
            cohort: {
                id: number;
                name: string;
                status: string;
                course_delivery: string;
                start_date: string;
            };
            assigned_at: string;
            can_edit_lessons: boolean;
            edit_granted_at: null | string;
            edit_granted_by: {
                id: number;
                full_name: string;
            } | null;
            /** @description Grading load: latest attempts without a grade in this cohort. */
            waiting_review: number;
            open_help: number;
        };
        SchoolInviteAcceptedResponse: {
            message: string;
        };
        TeamMember: {
            id: number;
            email: string;
            first_name: null | string;
            last_name: null | string;
            full_name: string;
            role: "instructor" | "admin";
            avatar_url: null | string;
            github_username: null | string;
            last_sign_in_at: null | string;
            /** @description False when the school-scoped response withholds account sign-in history. */
            sign_in_visible?: boolean;
            archived_at: null | string;
            invite_pending: boolean;
            created_at: string;
            is_self: boolean;
            /** @description Cohorts this person teaches, running first. Admins aren't assigned to cohorts, so theirs is usually empty. */
            teaching: components["schemas"]["TeamMemberTeaching"][];
            /** @description A cohort whose workspace lets the viewer message this person; null when there is none or this is the viewer's own page. */
            message_cohort_id: null | number;
            workload: components["schemas"]["TeamMemberWorkload"];
            safety: components["schemas"]["PersonSafety"] | null;
        };
        TeamMemberResponse: {
            team_member: components["schemas"]["TeamMember"];
        };
        Announcement: {
            cohort_email?: components["schemas"]["CohortUpdateEmailStatus"];
            id: number;
            title: string;
            /** @description Markdown. A draft's body may be empty. */
            body: string;
            /** @enum {string} */
            audience: "cohort" | "global" | "staff";
            /**
             * @description A scheduled update is a `draft` with `scheduled_for` set; it stays hidden from readers until the tick posts it.
             * @enum {string}
             */
            status: "draft" | "published" | "archived";
            pinned: boolean;
            /** @description When the update was posted; null on a draft. */
            published_at: string | null;
            archived_at: string | null;
            cohort_id: number | null;
            cohort_name: string | null;
            author: {
                id: number;
                full_name: string;
                email: string;
            } | null;
            read_at: string | null;
            unread: boolean;
            /** @description When the title or body last changed after posting. Readers see "Edited". */
            edited_at: string | null;
            edited_by: {
                id: number;
                full_name: string;
            } | null;
            /** @description The viewer may edit, post or delete it: its author or an admin, who can still post to its audience. False for learners. */
            can_edit: boolean;
            /** @description The viewer may archive this posted update: an admin, or staff on its cohort. False for drafts (deleted instead, see can_edit), archived updates and learners. */
            can_archive: boolean;
            /** @description A scheduled draft's send time (ISO 8601). The hourly tick posts it at the first run at or after this time, so it goes out within the hour. Null when not scheduled, and on every posted update. */
            scheduled_for: string | null;
            /** @description Whether a scheduled draft sends push when the tick posts it. False when not scheduled. */
            scheduled_send_push: boolean;
            /** @description IANA zone send times are chosen and shown in: the school's (Pacific/Guam by default). Cohorts have no zone of their own. */
            schedule_time_zone: string;
            /** @description Aggregate read counts for a posted or archived update the viewer manages (admins; instructors on its cohort), from GET /announcements/{id}. Never names who read it. Null in lists, on drafts and for viewers who don't manage the update. */
            read_summary: {
                /** @description People the update was sent to (in-app notifications written when it posted). */
                notified: number;
                /** @description How many of them have opened it. */
                read: number;
            } | null;
            created_at: string;
            updated_at: string;
            /** @description Reason a scheduled send was refused; null when no refusal is recorded. */
            schedule_failure: string | null;
        };
        AnnouncementsResponse: {
            announcements: components["schemas"]["Announcement"][];
            unread_count: number;
            meta: components["schemas"]["PaginationMeta"];
        };
        AnnouncementResponse: {
            announcement: components["schemas"]["Announcement"];
        };
        InstructorToday: {
            items: {
                id: number | string;
                user_id: number;
                cohort_id: number | null;
                full_name: string;
                cohort_name: string | null;
                text: string;
                action_label: string;
                /** @enum {string} */
                kind: "help" | "review" | "message" | "quiet" | "follow_up";
                since: string | null;
                web_path: string | null;
                native_path: string | null;
                student_record: boolean;
                urgent: boolean;
                /** @description Present on reviews past the configured review target. */
                overdue?: boolean;
                /**
                 * Format: date-time
                 * @description End of the target business day in Guam.
                 */
                expected_review_by?: string;
            }[];
            counts: {
                help?: number;
                review?: number;
                message?: number;
                quiet?: number;
                follow_up?: number;
            };
            upcoming: {
                title: string;
                starts_at: string;
                web_path: string;
            }[];
            attention_remaining: number;
            attendance_sessions?: {
                office_hour_id: number;
                title: string;
                starts_at: string;
                class_date: string;
                recorded: boolean;
                cohort_id: number;
                cohort_name: string;
            }[];
        };
        /** @description Set when this curriculum is one cohort's own copy: the cohort, the curriculum it was copied from (null once that is deleted) and when. */
        CurriculumCopyOrigin: {
            /** @description Null for an instructor who doesn’t teach that cohort. */
            cohort: {
                id: number;
                name: string;
            } | null;
            source_curriculum: null | {
                id: number;
                name: string;
            };
            /** Format: date-time */
            created_at: string;
        };
        /** @description Dry run of Make a copy for this cohort. Nothing is written. */
        CurriculumCopyPreview: {
            cohort: {
                id: number;
                name: string;
            };
            source_curriculum: null | {
                id: number;
                name: string;
            };
            /** @description The copy's name, e.g. "Web Development Bootcamp (Cohort 3)". */
            copy_name: string | null;
            /** @description The other cohorts that keep the shared curriculum and that the viewer may see by name. */
            shared_with: {
                id: number;
                name: string;
            }[];
            /** @description Other cohorts sharing the curriculum that the viewer doesn’t teach, as a number and never named. Always 0 for admins, who see every cohort. */
            shared_with_others_count: number;
            already_copied: boolean;
            /** @description The cohort's copy when already_copied. */
            copy_curriculum_id: number | null;
            can_copy: boolean;
            blockers: {
                /** @enum {string} */
                code: "source_missing" | "source_changed" | "cohort_source_mismatch" | "copy_not_needed" | "not_allowed" | "source_archived" | "copied_before" | "unassigned_learner_work";
                message: string;
            }[];
            /** @description Rows per table: what the copy creates (modules, lessons, content_blocks, learning_objectives, rubrics, rubric_criteria, knowledge_checks, objective_alignments, curriculum_resources) and the cohort's rows it moves to the copy's ids (cohorts, cohort_module_schedules, cohort_module_submission_windows, module_assignments, lesson_assignments, progresses, submissions, submission_criterion_results, knowledge_check_attempts, learning_plans, learning_plan_revisions, help_requests, messages, notifications, activity_events). */
            counts: {
                [key: string]: number;
            };
        };
        CurriculumCopyPreviewResponse: {
            curriculum_copy_preview: components["schemas"]["CurriculumCopyPreview"];
        };
        CurriculumCopy: {
            id: number;
            cohort: {
                id: number;
                name: string;
            };
            source_curriculum: null | {
                id: number;
                name: string;
            };
            copy_curriculum: {
                id: number;
                name: string;
            };
            created_by: null | {
                id: number;
                full_name: string;
            };
            /** Format: date-time */
            created_at: string;
            /** @description True when this request found the copy an earlier request made. */
            already_copied: boolean;
            /** @description Rows per table: what the copy creates (modules, lessons, content_blocks, learning_objectives, rubrics, rubric_criteria, knowledge_checks, objective_alignments, curriculum_resources) and the cohort's rows it moves to the copy's ids (cohorts, cohort_module_schedules, cohort_module_submission_windows, module_assignments, lesson_assignments, progresses, submissions, submission_criterion_results, knowledge_check_attempts, learning_plans, learning_plan_revisions, help_requests, messages, notifications, activity_events). */
            counts: {
                [key: string]: number;
            };
            /** @description Shared lesson id (as a string key) => the copy's lesson id, so the editor can reopen the lesson it was on. */
            lesson_ids: {
                [key: string]: number;
            };
        };
        CurriculumCopyResponse: {
            curriculum_copy: components["schemas"]["CurriculumCopy"];
        };
        CurriculumCopyConflict: {
            /** @description A message to show as is. */
            error: string;
            /** @enum {string} */
            code: "busy" | "content_moved" | "cohort_source_mismatch";
        };
        AnnouncementCreateRequest: {
            title: string;
            body: string;
            /** @enum {string} */
            audience: "cohort" | "global" | "staff";
            cohort_id?: number | null;
            /** @enum {string} */
            status?: "draft" | "published";
            pinned?: boolean;
            cohort_email?: components["schemas"]["CohortUpdateEmailRequest"];
            send_push?: boolean;
            /** @description One ID per composition, retained across retries. A replay returns the original record; reconcile changed fields with PATCH before accepting the save. */
            client_request_id?: string;
            /** @description With `status` `draft`: schedule the update for this time (ISO 8601 with a UTC offset, in the future, within a year). Refused with `status` `published`. */
            scheduled_for?: string | null;
        };
        /** @description One row of the Grading workbench's queue. No answer text: the review loads GET /api/v1/submissions/{id}. */
        GradingQueueItem: {
            id: number;
            enrollment_id: number | null;
            latest_submission_id: number | null;
            content_block_id: number;
            user_id: number;
            user_name: string;
            /** @enum {string|null} */
            grade: "A" | "B" | "C" | "R" | "P" | null;
            /**
             * @description The grading scale of the submission's curriculum: grades are P or R on Pass / Redo, and A, B, C or R on A / B / C / Redo.
             * @enum {string}
             */
            grading_scale: "letter_abc_redo" | "pass_redo";
            graded_at: string | null;
            num_submissions: number;
            created_at: string;
            updated_at: string;
            content_block_title: string;
            content_block_type: string;
            lesson_id: number;
            lesson_title: string;
            module_id: number;
            module_name: string;
            module_position: number | null;
            cohort_id: number | null;
            cohort_name: string | null;
            /** @enum {string|null} */
            course_delivery: "program" | "guided" | "self_paced" | null;
            /** @description The lesson's program week; null for a self-paced cohort. */
            week_number: number | null;
            /** @description Active grants applicable to this submission’s lesson, module week, or final project, including reasons. Included for personal-pace cohorts (possibly empty), or when the learner has an active grant. */
            extensions?: components["schemas"]["LearnerExtension"][];
            submission_window?: components["schemas"]["SubmissionWindowStatus"];
            /** @description The review target of the latest ungraded attempt, when the cohort has configured one. */
            review_sla?: {
                /** @description Business days after submission, through the end of the target day in Guam. Weekends and school holidays are excluded. */
                business_days: number;
                /**
                 * Format: date
                 * @description The Guam calendar date for instructor feedback, when a review target is set.
                 */
                expected_on: string;
                /**
                 * Format: date-time
                 * @description End of the target business day in Guam.
                 */
                expected_by: string;
                overdue: boolean;
            };
            /** @description Present only when the submission's cohort has GitHub grade suggestions enabled and a suggestion exists. */
            grade_suggestion?: components["schemas"]["SubmissionGradeSuggestion"];
        };
        /** @description Status chip counts inside the module, student and lesson filters. */
        GradingQueueCounts: {
            ungraded: number;
            redo: number;
            all: number;
            /** @description Ungraded latest attempts past their review target across all pages of the current cohort, module, lesson and student filters. Omitted when no cohort in scope has a review target. */
            overdue?: number;
        };
        /** @description A module or student with work in the chosen status (inside the other filters). The chosen one stays listed with count 0. */
        GradingQueueOption: {
            id: number;
            name: string;
            count: number;
        };
        /** @description A cohort and module in scope with any submissions, and how many latest attempts wait for review there. */
        GradingQueueModuleGrid: {
            cohort_id: number;
            cohort_name: string;
            module_id: number;
            module_name: string;
            waiting: number;
        };
        GradingQueueLesson: {
            id: number;
            title: string;
        };
        GradingQueueResponse: {
            submissions: components["schemas"]["GradingQueueItem"][];
            meta: components["schemas"]["PaginationMeta"];
            /** @description The item just before this page, so Previous keeps walking the list. */
            previous: components["schemas"]["GradingQueueItem"] | null;
            /** @description The item just after this page. */
            next: components["schemas"]["GradingQueueItem"] | null;
            counts: components["schemas"]["GradingQueueCounts"];
            modules: components["schemas"]["GradingQueueOption"][];
            students: components["schemas"]["GradingQueueOption"][];
            module_grids: components["schemas"]["GradingQueueModuleGrid"][];
            /** @description Modules eligible for GitHub sync within the selected cohort and module filter. */
            github_sync_module_ids?: number[];
            /** @description The lesson filter's title, when one is set. */
            lesson: components["schemas"]["GradingQueueLesson"] | null;
        };
        StudentWorkspaceStatus: {
            label: string;
            needs_attention: boolean;
            reasons: {
                code: string;
                label: string;
                since: string | null;
            }[];
            ungraded_count: number;
            redo_count: number;
            help_request_count: number;
            next_review_submission_id: number | null;
            active_intervention_count: number;
            active_intervention_id: number | null;
        };
        StudentWorkspaceEnrollment: {
            id: number;
            cohort_id: number;
            cohort_name: string;
            status: string;
        };
        StudentMediaSummary: {
            recordings_completed: number;
            recordings_total: number;
            lesson_videos_completed: number;
            lesson_videos_total: number;
            videos_completed: number;
        };
        StudentWorkspaceProgressResponse: {
            status: components["schemas"]["StudentWorkspaceStatus"] | null;
            enrollments: components["schemas"]["StudentWorkspaceEnrollment"][];
            media_summary: components["schemas"]["StudentMediaSummary"];
            personal_plan: components["schemas"]["PersonalLearningPlan"] | null;
            continue_lesson: {
                id: number;
                title: string;
            } | null;
            weekly_plan: components["schemas"]["WeeklyPlan"] | null;
            enrollment: {
                id: number;
                restart_version: string | null;
                status: string;
                access_expires_at: string | null;
                support_expires_at: string | null;
                first_opened_at: string | null;
                module_assignments: {
                    id: number;
                    module_id: number;
                    module_name: string;
                    module_type: string;
                    unlocked: boolean;
                    unlock_date_override: string | null;
                    available: boolean;
                    next_unlock_date: string | null;
                }[];
                /** @description True when learner reminders are enabled. False when reminders are off and this enrollment has reminder history. Omitted when reminders are off and there is no history. */
                learner_nudges_enabled?: boolean;
            };
            user: {
                id: number;
                full_name: string;
                email: string;
                github_username: string | null;
                avatar_url: string | null;
                last_sign_in_at: string | null;
                last_seen_at: string | null;
                last_active_at: string | null;
            };
            cohort: {
                id: number;
                name: string;
                start_date: string | null;
                status: string;
                /** @enum {unknown} */
                course_delivery: "program" | "guided" | "self_paced";
            };
            learning_evidence_scope: {
                /** @constant */
                kind: "enrollment";
                curriculum_id: number;
                curriculum_name: string;
                enrollment_count: number;
                /** @constant */
                shared_across_enrollments: false;
            };
            overall_progress: {
                completed: number;
                total: number;
                completed_lessons: number;
                total_lessons: number;
                percentage: number;
            };
            modules: {
                id: number;
                name: string;
                module_type: string;
                position: number;
                total_blocks: number;
                completed_blocks: number;
                progress_percentage: number;
                completed_lessons: number;
                total_lessons: number;
                lessons: {
                    id: number;
                    title: string;
                    lesson_type: string;
                    position: number;
                    release_day: number;
                    required: boolean;
                    review_status: string | null;
                    learner_status: components["schemas"]["LearnerLessonStatus"] | null;
                    submission_window: components["schemas"]["SubmissionWindowStatus"];
                    assigned: boolean;
                    available: boolean;
                    unlock_date: string | null;
                    total_blocks: number;
                    completed_blocks: number;
                    completed: boolean;
                    lesson_assignment: {
                        id: number;
                        unlocked: boolean;
                        unlock_date_override: string | null;
                    } | null;
                    blocks: {
                        id: number;
                        title: string | null;
                        block_type: string;
                        position: number;
                        status: string;
                        completed_at: string | null;
                        submission: {
                            id: number;
                            grade: string | null;
                            feedback: string | null;
                            submitted_at: string;
                            graded_at: string | null;
                        } | null;
                    }[];
                    submitted_without_review?: boolean;
                }[];
            }[];
            recent_activity: {
                content_block_id: number;
                block_title: string | null;
                block_type: string;
                completed_at: string | null;
            }[];
            can_message: boolean;
            course_certificate?: components["schemas"]["StaffCourseCertificate"];
            attendance?: components["schemas"]["AttendanceSummary"];
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
            review_response_time?: string;
        };
        CohortModuleLearning: {
            id: number;
            assigned_count: number;
            assigned_enrollment_ids: number[];
            completed_lessons: number;
            total_lessons: number;
            progress_percentage: number;
            name: string;
            module_type: string;
            position: number;
            lessons_count: number;
            assigned: boolean;
            default_unlocked: boolean;
            unlocked_count: number;
            accessible_count: number;
            module_start_date: string | null;
            uses_default_start_date: boolean;
            requires_github: boolean;
            repository_name: string | null;
            week_count: number;
            submission_windows: components["schemas"]["SubmissionWindowStatus"][];
        };
        CohortWorkspaceResponse: {
            cohort: {
                id: number;
                /** @description Feature-switch map; feature names can evolve. */
                features: {
                    [key: string]: boolean;
                };
                /** @description Whether this staff cohort can use the class-template setup checklist. */
                class_setup_available?: boolean;
                /** @description Present and true when this viewer may read the cohort's hint helper conversations and the cohort has the helper on or has conversations. */
                study_helper_conversations_available?: boolean;
                /** @description Whether this viewer can download the cohort's grades and progress. */
                grade_progress_csv_available?: boolean;
                name: string;
                cohort_type: string;
                course_delivery: string;
                public_checkout_enabled: boolean;
                offering_readiness: {
                    curriculum_assigned: boolean;
                    price_set: boolean;
                    price_verified: boolean;
                    support_instructor_set: boolean;
                    published_content: boolean;
                    cohort_active: boolean;
                    purchase_terms_set?: boolean;
                    review_response_time_set?: boolean;
                };
                offering_price_verified: components["schemas"]["OfferingPriceVerification"] | null;
                instructor_assigned: boolean;
                public_title: string | null;
                public_description: string | null;
                public_image_url: string | null;
                stripe_price_id: string | null;
                public_price_cents: number | null;
                support_instructor_id: number | null;
                self_paced_access_months: number;
                self_paced_support_weeks: number;
                purchase_terms_text?: string | null;
                purchase_terms_version?: string | null;
                guided_access_ends_on: string | null;
                guided_support_ends_on: string | null;
                curriculum_id: number;
                curriculum_name: string;
                start_date: string | null;
                end_date: string | null;
                github_organization_name: string | null;
                repository_name: string | null;
                requires_github: boolean;
                status: string;
                settings: ({
                    next_step?: components["schemas"]["CourseCompletionNextStep"];
                } & {
                    [key: string]: unknown;
                }) | null;
                enrolled_count: number;
                active_count: number;
                announcements: unknown[];
                recordings: unknown[];
                class_resources: unknown[];
                office_hours: {
                    id: number;
                    cohort_id: number;
                    title: string;
                    description: string | null;
                    starts_at: string;
                    ends_at: string;
                    meeting_url: string;
                    timezone: string;
                    recurrence: string;
                    event_kind: string;
                    active: boolean;
                    occurrences: components["schemas"]["OfficeHourOccurrence"][];
                    created_by: {
                        id: number;
                        full_name: string;
                        email: string;
                    } | null;
                }[];
                office_hour_occurrences: components["schemas"]["OfficeHourOccurrence"][];
                recording_library_count: number;
                uploaded_recordings_count: number;
                students: {
                    enrollment_id: number;
                    user_id: number;
                    full_name: string;
                    email: string;
                    github_username: string | null;
                    status: string;
                    enrolled_at: string | null;
                    invited_at: string | null;
                    joined_at: string | null;
                    last_sign_in_at: string | null;
                    last_seen_at: string | null;
                    last_active_at: string | null;
                    /** @description Recorded invite email send time. May remain present after school membership becomes active. */
                    invite_sent_at: string | null;
                    invite_expires_at: string | null;
                    invite_last_error: string | null;
                    /** @description Whether school membership or legacy app account access is pending. */
                    invite_pending: boolean;
                    /** @description Invitation status. Accepted describes ready account access. Use invite_sent_at for evidence of a recorded send. */
                    invite_delivery_status: string | null;
                    invite_state: string;
                    module_assignments: {
                        id: number;
                        module_id: number;
                        module_name: string;
                        unlocked: boolean;
                        unlock_date_override: string | null;
                    }[];
                    attendance?: components["schemas"]["AttendanceSummary"];
                    study_helper_readiness?: components["schemas"]["StudyHelperReadiness"] | null;
                }[];
                modules: components["schemas"]["CohortModuleLearning"][];
                public_slug: string | null;
                public_outcomes: string | null;
                public_duration: string | null;
                public_prerequisites: string | null;
                public_preview: string | null;
                /** @description Paces (weeks) learners choose from in a guided or self-paced course; null when learner-chosen pace is off (W9.1). */
                learner_pace_weeks: number[] | null;
                /** @description Months of lesson access from each learner’s start. A fixed access date takes precedence. */
                guided_access_months?: number;
                /** @description Weeks of support from each learner’s start, capped at the access expiry. A fixed support date takes precedence. */
                guided_support_weeks?: number;
                /** @description Business days after submission, through the end of the target day in Guam. Weekends and school holidays are excluded. */
                review_sla_business_days?: number;
                unlisted: boolean;
                seat_limit: number | null;
                seats_taken: number;
                seats_remaining: number | null;
                sold_out: boolean;
                occupied_enrollments_count?: number;
                pending_checkouts_count?: number;
                review_offer?: components["schemas"]["ReviewOffer"];
                instructor_response_target?: string | null;
                course_sales?: {
                    revision: number;
                    test_student_email: string | null;
                    blocked_reason: string | null;
                };
                course_review_work_marked?: boolean;
                course_review_work_block?: components["schemas"]["CourseReviewWorkBlockSummary"] | null;
            };
        };
        StudentCommunicationMessage: {
            id: number;
            body: string | null;
            created_at: string;
            author_name: string;
            direct_conversation_id: number | null;
            channel_id: number | null;
            parent_message_id: number | null;
            channel_name?: string;
            blocked: boolean;
            can_open: boolean;
        };
        StudentCommunicationMeeting: {
            id: number;
            starts_at: string;
            ends_at: string;
            status: string;
            instructor_name: string;
        };
        StudentCommunicationResponse: {
            communication: {
                messages: components["schemas"]["StudentCommunicationMessage"][];
                channel_activity: components["schemas"]["StudentCommunicationMessage"][];
                meetings: components["schemas"]["StudentCommunicationMeeting"][];
                can_message: boolean;
                channels: {
                    id: number;
                    name: string;
                }[];
            };
        };
        LearningInsightEvidenceContext: {
            id: string;
            /** @enum {unknown} */
            kind: "rubric_criterion" | "aligned_submission" | "knowledge_check";
            state: string;
            label: string;
            value: string;
            occurred_at: string;
            submission_id?: number;
            knowledge_check_id?: number;
            attempt_id?: number;
            attempt_count?: number;
            content_block_id: number;
            lesson_id: number;
            module_id: number;
            current_submission: boolean;
            github_checks: {
                total: number;
                passed: number;
                failed: number;
                pending: number;
            } | null;
            lesson_title: string;
            module_name: string;
        };
        LearningInsightContextResponse: {
            learning_insights: {
                generated_at: string;
                evidence_scope: {
                    /** @constant */
                    kind: "enrollment";
                    curriculum_id: number;
                    curriculum_name: string;
                    /** @constant */
                    completion_and_watch_time_excluded: true;
                };
                cohort: {
                    id: number;
                    name: string;
                };
                summary: {
                    objective_count: number;
                    learner_count: number;
                    demonstrated_count: number;
                    developing_count: number;
                    needs_revision_count: number;
                    not_evidenced_count: number;
                    open_redo_count: number;
                    revision_pattern_count: number;
                };
                rule: {
                    version: string;
                    demonstrated: string;
                    needs_revision: string;
                    developing: string;
                    not_evidenced: string;
                    automation_boundary: string;
                };
                objectives: {
                    id: number;
                    code: string;
                    title: string;
                    description: string | null;
                    success_criteria: string;
                    demonstrated_count: number;
                    learner_count: number;
                    demonstrated_percentage: number;
                    status_counts: {
                        demonstrated: number;
                        developing: number;
                        needs_revision: number;
                        not_evidenced: number;
                    };
                    students: {
                        enrollment_id: number;
                        user: {
                            id: number;
                            full_name: string;
                            email: string;
                        };
                        /** @enum {unknown} */
                        status: "demonstrated" | "developing" | "needs_revision" | "not_evidenced";
                        evidence_count: number;
                        last_evidence_at: string | null;
                        evidence: components["schemas"]["LearningInsightEvidenceContext"][];
                    }[];
                }[];
                revision_patterns: {
                    content_block: {
                        id: number;
                        title: string;
                    };
                    lesson: {
                        id: number;
                        title: string;
                    };
                    module: {
                        id: number;
                        name: string;
                    };
                    objective_ids: number[];
                    learners_with_work: number;
                    affected_learner_count: number;
                    open_redo_count: number;
                    repeat_attempt_count: number;
                    failed_check_count: number;
                    redo_percentage: number;
                    records: {
                        submission_id: number;
                        user: {
                            id: number;
                            full_name: string;
                        };
                        grade: string | null;
                        attempt_count: number;
                        github_checks: {
                            total: number;
                            passed: number;
                            failed: number;
                            pending: number;
                        };
                        updated_at: string;
                    }[];
                }[];
            };
        };
        LearningPlanMilestone: {
            title: string;
            due_on: string;
            lesson_ids: number[];
        };
        LearningPlanLessonOverride: {
            lesson_id: number;
            required: boolean;
            reason: string;
        };
        /** @description A saved learning plan as staff edit it. Students read the projection (PersonalLearningPlan), never this. */
        LearningPlanSnapshot: {
            active: boolean;
            title: string;
            description: string | null;
            target_date: string | null;
            next_check_in_on: string | null;
            milestones: components["schemas"]["LearningPlanMilestone"][];
            lesson_overrides: components["schemas"]["LearningPlanLessonOverride"][];
            /**
             * @description Included only in revisions of a chosen pace.
             * @enum {string}
             */
            source?: "learner_pace";
            /** @description Included only in revisions of a chosen pace. */
            pace_weeks?: number | null;
        };
        LearningPlanRecord: {
            active: boolean;
            title: string;
            description: string | null;
            target_date: string | null;
            next_check_in_on: string | null;
            milestones: components["schemas"]["LearningPlanMilestone"][];
            lesson_overrides: components["schemas"]["LearningPlanLessonOverride"][];
            id: number;
            lock_version: number;
            updated_at: string;
            /**
             * @description A staff plan, or one generated from a chosen pace (W9.1). Saving in the editor makes it a staff plan.
             * @enum {string}
             */
            source: "staff" | "learner_pace";
            pace_weeks: number | null;
            /** @description Pace changes the learner has made. */
            pace_changes_count: number;
        };
        /** @description A lesson assigned to the student, in course order, with where this student stands on it. */
        LearningPlanEditorLesson: {
            id: number;
            title: string;
            module_id: number;
            module_name: string;
            standard_required: boolean;
            /** @description Week of the module the lesson releases in; null for self-paced courses, which show numbered sections instead. */
            week: number | null;
            status: components["schemas"]["LearnerLessonStatus"];
            /** @description Every step handed in (done or waiting for review), from LearnerProgress. */
            completed: boolean;
        };
        LearningPlanRevision: {
            id: number;
            author: string;
            created_at: string;
            snapshot: components["schemas"]["LearningPlanSnapshot"];
        };
        /** @description Staff-only learning plan editor payload for one enrollment. */
        LearningPlanManagement: {
            learning_plan: components["schemas"]["LearningPlanRecord"] | null;
            lessons: components["schemas"]["LearningPlanEditorLesson"][];
            revisions: components["schemas"]["LearningPlanRevision"][];
        };
        LearningPlanUpdateRequest: {
            learning_plan: {
                active: boolean;
                title?: string;
                description?: string | null;
                target_date?: string | null;
                next_check_in_on?: string | null;
                milestones?: components["schemas"]["LearningPlanMilestone"][];
                lesson_overrides?: components["schemas"]["LearningPlanLessonOverride"][];
                lock_version?: number;
            };
        };
        PrivateMeetingSlot: {
            instructor_time_zone?: string | null;
            id: number;
            starts_at: string;
            ends_at: string;
            instructor_id: number;
            instructor_name: string;
            available: boolean;
        };
        PrivateMeetingBooking: {
            instructor_time_zone?: string | null;
            id: number;
            cohort_id: number;
            instructor_name: string;
            starts_at: string;
            ends_at: string;
            zoom_url: string | null;
            status: string;
            week_number: number;
            reschedule_count: number;
        };
        PrivateMeetingCohort: {
            id: number;
            name: string;
            start_date: string;
            end_date: string | null;
            instructor_id: number;
            instructor_name: string;
            /** @description Contact the learner is permitted to message for scheduling help, or null when no contact is available. */
            message_instructor_id?: number | null;
            /** @description Display name for message_instructor_id, or null when no contact is available. */
            message_instructor_name?: string | null;
            /** @description False when new bookings and reschedules are unavailable and only existing upcoming bookings remain visible to join or cancel. */
            booking_enabled?: boolean;
            weeks: number;
            timezone: string;
            duration_minutes: number;
            reschedule_cutoff_hours: number;
            max_student_changes: number;
            bookable_week_numbers: number[];
            bookings: components["schemas"]["PrivateMeetingBooking"][];
            slots: components["schemas"]["PrivateMeetingSlot"][];
        };
        PrivateMeetingsResponse: {
            cohorts: components["schemas"]["PrivateMeetingCohort"][];
        };
        StaffPrivateMeetingBooking: {
            id: number;
            cohort_id: number;
            instructor_name: string;
            starts_at: string;
            ends_at: string;
            zoom_url: string | null;
            status: string;
            week_number: number;
            reschedule_count: number;
            student_name: string;
            student_id: number;
        };
        /** @description A cohort's meetings that the viewer hosts (or any cohort, for admins). */
        StaffPrivateMeetingCohort: {
            id: number;
            name: string;
            start_date: string;
            end_date: string | null;
            instructor_id: number;
            instructor_name: string;
            weeks: number;
            timezone: string;
            reschedule_cutoff_hours: number;
            max_student_changes: number;
            slots: components["schemas"]["PrivateMeetingSlot"][];
            bookings: components["schemas"]["StaffPrivateMeetingBooking"][];
        };
        StaffContact: {
            id: number;
            full_name: string;
        };
        /** @description A running cohort the instructor teaches, with meetings switched on, that someone else hosts or that has no host yet. */
        StaffMeetingOtherCohort: {
            id: number;
            name: string;
            /** @description Who hosts this cohort's meetings; null until an admin turns meetings on for it. */
            host: components["schemas"]["StaffContact"] | null;
        };
        StaffPrivateMeetingsResponse: {
            cohorts: components["schemas"]["StaffPrivateMeetingCohort"][];
            /** @description Empty for admins. */
            other_cohorts: components["schemas"]["StaffMeetingOtherCohort"][];
            /** @description Admins who can turn meetings on or change the host. Empty for admins. */
            admin_contacts: components["schemas"]["StaffContact"][];
        };
        /** @description One reply (U-4.7): a staff reply, or the learner's follow-up (`from_student`). `resolved_request` is true for the reply sent with Reply & resolve. */
        HelpRequestReply: {
            id: number;
            body: string;
            resolved_request: boolean;
            /** @description True for the learner's own follow-up in the thread. Always sent; optional for older clients. */
            from_student?: boolean;
            author: {
                id: number;
                full_name: string;
            };
            created_at: string;
        };
        /** @description The latest follow-up plan started from this request, in the request's cohort. */
        HelpRequestFollowUp: {
            id: number;
            status: components["schemas"]["InterventionStatus"];
            destination: components["schemas"]["RecordDestination"] | null;
        };
        HelpRequestReplyResponse: {
            help_request: components["schemas"]["HelpRequest"];
            reply: components["schemas"]["HelpRequestReply"];
            /** @description True when this was a retry: the reply saved by an earlier request with the same `client_request_id` is returned and nobody is notified again. */
            replayed: boolean;
        };
        PublicCourse: {
            id: number;
            name: string;
            description: string | null;
            image_url: string | null;
            curriculum_name: string;
            signup_open?: boolean;
            checkout_available: boolean;
            price_cents: number | null;
            currency: string;
            access_months: number | null;
            includes_private_meetings: boolean;
            instructor_message_weeks: number | null;
            instructor_response_target: string | null;
            includes_individual_project_review: boolean;
            purchase_terms_required: boolean;
            purchase_terms_version: string | null;
            purchase_terms_text: string | null;
            outcomes: string | null;
            duration: string | null;
            prerequisites: string | null;
            preview: string | null;
            slug: string;
            lesson_count: number;
            syllabus: {
                title: string;
                lessons: string[];
            }[];
            /** @enum {string} */
            course_delivery: "self_paced" | "guided";
            unlisted: boolean;
            guided_access_ends_on: string | null;
            guided_support_ends_on: string | null;
            start_date: string | null;
            seat_limit: number | null;
            seats_taken: number | null;
            seats_remaining: number | null;
            sold_out: boolean;
            review_offer: components["schemas"]["ReviewOffer"];
        };
        PublicCourseResponse: {
            offering: components["schemas"]["PublicCourse"];
        };
        StartHereDismissalResponse: {
            dismissed: boolean;
        };
        /** @description A cohort using the curriculum. */
        CurriculumUsageCohort: {
            id: number;
            name: string;
            /** @enum {string} */
            status: "upcoming" | "active" | "completed" | "archived";
            /** @enum {string} */
            course_delivery: "program" | "guided" | "self_paced";
            /** Format: date */
            start_date: string | null;
            /** Format: date */
            end_date: string | null;
            /** @description A self-paced course with public checkout on (an offering). */
            on_sale: boolean;
            students: number;
            /** @description Latest attempts without a grade, as Grading counts them. */
            waiting: number;
            /** @description Open help requests; null where help requests are switched off. */
            open_help: number | null;
        };
        /** @description A cohort’s schedule for the module; dates are null for self-paced cohorts. */
        ModuleUsageCohort: {
            id: number;
            name: string;
            /** @enum {string} */
            status: "upcoming" | "active" | "completed" | "archived";
            /** @enum {string} */
            course_delivery: "program" | "guided" | "self_paced";
            /** Format: date */
            start_date: string | null;
            /** Format: date */
            end_date: string | null;
            /** @description A self-paced course with public checkout on (an offering). */
            on_sale: boolean;
            /** @description False when the cohort’s content defaults leave this module out. */
            assigned: boolean;
            /** Format: date */
            starts_on: string | null;
            /** Format: date */
            ends_on: string | null;
            /** @description Every attempt, as Grading’s All filter counts them. */
            submissions: number;
            /** @description Latest attempts without a grade, as Grading counts them. */
            waiting: number;
            /** @description Open help requests; null where help requests are switched off. */
            open_help: number | null;
        };
        /** @description A cohort the lesson is used in. */
        LessonUsageCohort: {
            id: number;
            name: string;
            /** @enum {string} */
            status: "upcoming" | "active" | "completed" | "archived";
            /** @enum {string} */
            course_delivery: "program" | "guided" | "self_paced";
            /** Format: date */
            start_date: string | null;
            /** Format: date */
            end_date: string | null;
            /** @description A self-paced course with public checkout on (an offering). */
            on_sale: boolean;
            assigned: boolean;
            /**
             * Format: date
             * @description When the lesson opens in this cohort; null for self-paced cohorts and archived lessons.
             */
            release_date: string | null;
            /** @description Every attempt, as Grading’s All filter counts them. */
            submissions: number;
            /** @description Latest attempts without a grade, as Grading counts them. */
            waiting: number;
            /** @description Open help requests; null where help requests are switched off. */
            open_help: number | null;
        };
        UsageLessonRef: {
            id: number;
            title: string;
            module_id: number;
            archived: boolean;
        };
        /** @description Where a curriculum is used (staff). */
        CurriculumUsage: {
            /** @constant */
            type: "curriculum";
            id: number;
            name: string;
            description: string | null;
            /** @enum {string} */
            status: "draft" | "active" | "archived";
            total_weeks: number | null;
            /** @description Imported from a course package (ZIP). */
            imported: boolean;
            package_revision: string | null;
            /** @description Whether the viewer may edit its lessons (LessonEditAccess). */
            can_edit: boolean;
            modules: {
                id: number;
                name: string;
                module_type: string;
                position: number;
                scheduled_day_names: string[];
                lessons_count: number;
            }[];
            cohorts: components["schemas"]["CurriculumUsageCohort"][];
            /** @description Cohorts on the same curriculum the viewer doesn’t teach, as a number and never named. Always 0 for admins, who see every cohort. */
            other_cohorts_count: number;
            /** @description Set when this curriculum is one cohort’s own copy. */
            copy_of: {
                /** @description Null when the viewer doesn’t teach the cohort. */
                cohort: {
                    id: number;
                    name: string;
                } | null;
                source_curriculum: {
                    id: number;
                    name: string;
                } | null;
                created_by: {
                    id: number;
                    name: string;
                } | null;
                created_at: string;
            } | null;
            /** @description Copies made from this curriculum for cohorts the viewer can see, newest first. */
            copies: {
                id: number;
                cohort: {
                    id: number;
                    name: string;
                };
                copy_curriculum: {
                    id: number;
                    name: string;
                };
                created_by: {
                    id: number;
                    name: string;
                } | null;
                created_at: string;
                lessons_count: number | null;
            }[];
            other_copies_count: number;
            rubrics: {
                id: number;
                title: string;
                active: boolean;
                criteria_count: number;
                lessons: components["schemas"]["UsageLessonRef"][];
            }[];
            objectives: {
                id: number;
                code: string;
                title: string;
                active: boolean;
                lessons: components["schemas"]["UsageLessonRef"][];
            }[];
            totals: {
                waiting: number;
                open_help: number | null;
                resources: number;
            };
            /** @description The course package this curriculum was imported from. */
            package_key: string | null;
        };
        /** @description Where a module is used (staff). */
        ModuleUsage: {
            /** @constant */
            type: "module";
            id: number;
            name: string;
            description: string | null;
            module_type: string;
            scheduled_day_names: string[];
            week_count: number;
            curriculum: {
                id: number;
                name: string;
            };
            can_edit: boolean;
            lessons: {
                id: number;
                title: string;
                lesson_type: string;
                release_day: number;
                week: number;
                day_name: string;
                required: boolean;
                archived: boolean;
                has_work: boolean;
            }[];
            cohorts: components["schemas"]["ModuleUsageCohort"][];
            /** @description Cohorts on the same curriculum the viewer doesn’t teach, as a number and never named. Always 0 for admins, who see every cohort. */
            other_cohorts_count: number;
            totals: {
                submissions: number;
                waiting: number;
                open_help: number | null;
            };
        };
        /** @description Where a lesson is used (staff). */
        LessonUsage: {
            /** @constant */
            type: "lesson";
            id: number;
            title: string;
            lesson_type: string;
            required: boolean;
            archived: boolean;
            release_day: number;
            week: number;
            day_name: string;
            curriculum: {
                id: number;
                name: string;
            };
            module: {
                id: number;
                name: string;
            };
            can_edit: boolean;
            blocks: {
                id: number;
                block_type: string;
                title: string | null;
                has_work: boolean;
            }[];
            objectives: {
                id: number;
                code: string;
                title: string;
            }[];
            cohorts: components["schemas"]["LessonUsageCohort"][];
            /** @description Cohorts on the same curriculum the viewer doesn’t teach, as a number and never named. Always 0 for admins, who see every cohort. */
            other_cohorts_count: number;
            /** @description The newest open help requests on this lesson, up to five per cohort the viewer can see (no message text), newest first. */
            help_requests: {
                id: number;
                status: string;
                urgency: string;
                category: string;
                cohort_id: number;
                created_at: string;
                student: {
                    id: number;
                    name: string;
                } | null;
            }[];
            totals: {
                submissions: number;
                waiting: number;
                open_help: number | null;
            };
            /** @description Learner activity on this lesson's blocks and exercises in the cohorts the viewer can see. */
            activity: {
                count: number;
                /** @description The newest ten events, newest first. */
                recent: {
                    id: number;
                    event_type: string;
                    /** Format: date-time */
                    created_at: string;
                    cohort_id: number;
                    actor: components["schemas"]["RecordDetailPerson"];
                    subject: components["schemas"]["RecordDetailPerson"];
                }[];
            };
        };
        RecordUsageResponse: {
            usage: components["schemas"]["CurriculumUsage"] | components["schemas"]["ModuleUsage"] | components["schemas"]["LessonUsage"];
        };
        /** @description A person by id and display name. */
        RecordDetailPerson: {
            id: number;
            name: string;
        };
        /** @description A cohort the viewer can see. */
        RecordDetailCohort: {
            id: number;
            name: string;
            course_delivery: string;
            status: string;
        };
        RecordingDetail: {
            /** @constant */
            type: "recording";
            id: number;
            title: string;
            description: string | null;
            /** @enum {string} */
            status: "draft" | "published";
            source: string;
            /** @description The link for external recordings; null for uploads (stream through the recordings API). */
            url: string | null;
            duration_seconds: number | null;
            /** Format: date */
            recorded_date: string | null;
            /** Format: date-time */
            published_at: string | null;
            /** Format: date-time */
            created_at: string;
            uploaded_by: components["schemas"]["RecordDetailPerson"] | null;
            cohort: components["schemas"]["RecordDetailCohort"];
            /** @description Program week of the recorded date; null for self-paced or undated. */
            week: number | null;
            can_edit: boolean;
            lessons: {
                lesson: {
                    id: number;
                    title: string;
                    archived: boolean;
                };
                module: {
                    id: number;
                    name: string;
                };
                week: number | null;
                block: {
                    id: number;
                    title: string | null;
                } | null;
                sections: {
                    label: string;
                    start_seconds: number;
                    end_seconds: number;
                    required: boolean;
                }[];
            }[];
            /** @description Learners in the cohort with read access. */
            students_count: number;
            /** @description Learners in the cohort who have started it, across every page. */
            watchers_count: number;
            /** @description Learners in the cohort who finished it. */
            completed_count: number;
            /** @description Pass as watchers_after for the next watchers, or null after the last. */
            watchers_next_after: number | null;
            /** @description Up to 25 watchers, in the order they started watching (a fixed order, so paging never skips or repeats anyone). */
            watchers: {
                student: components["schemas"]["RecordDetailPerson"];
                progress_percentage: number;
                completed: boolean;
                /** Format: date-time */
                last_watched_at: string | null;
            }[];
            duration_display: string | null;
        };
        OfficeHourDetail: {
            /** @constant */
            type: "office_hour";
            id: number;
            title: string;
            description: string | null;
            /** @enum {string} */
            event_kind: "office_hours" | "live_class";
            /** @enum {string} */
            recurrence: "once" | "weekly";
            active: boolean;
            /** Format: date-time */
            starts_at: string;
            /** Format: date-time */
            ends_at: string;
            timezone: string;
            meeting_url: string;
            upcoming: {
                /** Format: date-time */
                starts_at: string;
                /** Format: date-time */
                ends_at: string;
            }[];
            cohort: components["schemas"]["RecordDetailCohort"];
            scheduled_by: components["schemas"]["RecordDetailPerson"] | null;
            teaching_team: components["schemas"]["RecordDetailPerson"][];
            /** @description Active learners in the cohort. Attendance isn't recorded. */
            invited_count: number;
            can_edit: boolean;
        };
        PrivateMeetingDetail: {
            /** @constant */
            type: "private_meeting";
            id: number;
            /** @enum {string} */
            status: "confirmed" | "canceled";
            /** Format: date-time */
            starts_at: string;
            /** Format: date-time */
            ends_at: string;
            week_number: number;
            timezone: string;
            zoom_url: string | null;
            reschedule_count: number;
            cohort: components["schemas"]["RecordDetailCohort"];
            student: components["schemas"]["RecordDetailPerson"];
            host: components["schemas"]["RecordDetailPerson"];
            /** @description The viewer's own conversation with the student in this cohort, if one exists. */
            direct_conversation_id: number | null;
            history: {
                action: string;
                actor: components["schemas"]["RecordDetailPerson"];
                /** Format: date-time */
                created_at: string;
                /** Format: date-time */
                previous_starts_at: string | null;
            }[];
        };
        LearningPlanDetail: {
            /** @constant */
            type: "learning_plan";
            id: number;
            title: string;
            description: string | null;
            active: boolean;
            /** Format: date */
            target_date: string | null;
            /** Format: date */
            next_check_in_on: string | null;
            /** Format: date-time */
            updated_at: string;
            cohort: components["schemas"]["RecordDetailCohort"];
            student: components["schemas"]["RecordDetailPerson"];
            enrollment_status: string;
            lesson_exceptions_count: number;
            milestones: {
                title: string;
                /** Format: date */
                due_on: string | null;
                completed_count: number;
                lessons: {
                    id: number;
                    title: string;
                    module_id: number | null;
                    module_name: string | null;
                    status: string | null;
                    completed: boolean;
                    assigned: boolean;
                }[];
            }[];
            revisions_count: number;
            revisions: {
                id: number;
                author: components["schemas"]["RecordDetailPerson"];
                /** Format: date-time */
                created_at: string;
                /** @description Parts that changed from the revision before, or ["created"] for the first. */
                changes: string[];
            }[];
        };
        ChannelDetail: {
            /** @constant */
            type: "channel";
            id: number;
            name: string;
            description: string | null;
            /** @enum {string} */
            visibility: "cohort" | "staff_only";
            /** @enum {string} */
            status: "active" | "archived";
            cohort: components["schemas"]["RecordDetailCohort"] | null;
            workspace: {
                id: number;
                name: string;
                workspace_type: string;
            };
            can_manage: boolean;
            members: {
                count: number;
                staff_count: number;
                /** @description The first 50 members for admins; null for instructors, who get the counts. */
                list: {
                    id: number;
                    name: string;
                    /** @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise. */
                    role: string | null;
                }[] | null;
            };
            activity: {
                messages_count: number;
                last_7_days: number;
                /** Format: date-time */
                last_message_at: string | null;
                recent: {
                    id: number;
                    author: components["schemas"]["RecordDetailPerson"];
                    /** Format: date-time */
                    created_at: string;
                    hidden: boolean;
                    /** @description One line; "Message hidden" when either person blocked the other. */
                    preview: string;
                }[];
            };
        };
        RubricDetail: {
            /** @constant */
            type: "rubric";
            id: number;
            title: string;
            description: string | null;
            active: boolean;
            curriculum: {
                id: number;
                name: string;
            };
            can_edit: boolean;
            criteria: {
                id: number;
                title: string;
                description: string;
                objective: {
                    id: number;
                    code: string;
                    title: string;
                } | null;
            }[];
            uses: {
                lesson: {
                    id: number;
                    title: string;
                    archived: boolean;
                };
                module: {
                    id: number;
                    name: string;
                };
                block: {
                    id: number;
                    title: string | null;
                    block_type: string;
                };
                /** @description Graded latest attempts in cohorts the viewer can count. */
                graded: number;
            }[];
            cohorts: components["schemas"]["RecordDetailCohort"][];
            /** @description Cohorts on the curriculum the viewer doesn't teach, as a number, never named. */
            other_cohorts_count: number;
        };
        ActivityEventDetail: {
            /** @constant */
            type: "activity_event";
            id: number;
            event_type: string;
            category: string | null;
            /** @enum {string} */
            evidence: "server_record" | "player_reported";
            /** Format: date-time */
            created_at: string;
            actor: {
                id: number;
                name: string;
                /** @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise. */
                role: string | null;
            };
            subject: {
                id: number;
                name: string;
                /** @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise. */
                role: string | null;
            };
            /** @description Null when the event has no cohort or the viewer can't see it. */
            cohort: components["schemas"]["RecordDetailCohort"] | null;
            record_type: string | null;
            record_label: string | null;
            /** @description The subject record, when it belongs to the event's cohort and learner. */
            record: {
                /** @enum {string} */
                kind: "submission" | "lesson" | "recording";
                id: number;
                cohort_id: number;
                student_id: number;
                lesson_id: number | null;
                content_block_id: number | null;
            } | null;
        };
        RecordDetailResponse: {
            detail: components["schemas"]["RecordingDetail"] | components["schemas"]["OfficeHourDetail"] | components["schemas"]["PrivateMeetingDetail"] | components["schemas"]["LearningPlanDetail"] | components["schemas"]["ChannelDetail"] | components["schemas"]["RubricDetail"] | components["schemas"]["ActivityEventDetail"] | components["schemas"]["RecoveryPlanDetail"] | components["schemas"]["ContentReportDetail"] | components["schemas"]["OfferingDetail"];
        };
        TeamMemberWorkload: {
            /** @description Active follow-up plans this person owns. */
            follow_ups_count: number;
            /** @description Up to 10 of them, soonest follow-up first. */
            follow_ups: {
                id: number;
                status: string;
                severity: string;
                next_follow_up_at: string | null;
                student: {
                    id: number;
                    name: string;
                };
                cohort: {
                    id: number;
                    name: string;
                };
            }[];
            /** @description Open or acknowledged help requests this person owns. */
            owned_help_count: number;
        };
        /**
         * @description What a lesson is to a learner, read from its blocks (LessonKind). The stored lesson_type is not reliable: imports store exercise for nearly every lesson.
         * @enum {string}
         */
        LessonKind: "exercise" | "project" | "video" | "recording" | "checkpoint" | "reading";
        CourseOutlineLesson: {
            id: number;
            title: string;
            kind: components["schemas"]["LessonKind"];
            /** @description Position in course order among the learner's listed lessons, from 1. */
            number: number;
            status: components["schemas"]["LearnerLessonStatus"];
            required: boolean;
            available: boolean;
            /** @description Unlock date of a locked lesson in a dated program; null when open or self-paced. */
            opens_on: string | null;
            /** @description The learner can act on it now (LearnerProgress#actionable?). False while the enrollment is paused or ended, and in the library. */
            todo: boolean;
            /** @description The block a Redo was requested on, for a #block- anchor. */
            redo_block_id: number | null;
            /** @description Soft personal-pace milestone date, or effective firm submission date when a finite learner window differs from the cohort window. Extensions only add time; unrestricted windows remain open. */
            due_on?: string | null;
            submission_window?: components["schemas"]["SubmissionWindowStatus"];
            /** @description Present on staff course outline reads with include_unassigned=true. False when the lesson is in the cohort curriculum but not assigned to this learner. */
            assigned?: boolean;
            submitted_without_review?: boolean;
        };
        CourseOutlineNextLesson: {
            id: number;
            title: string;
            kind: components["schemas"]["LessonKind"];
            /** @description Position in course order among the learner's listed lessons, from 1. */
            number: number;
            status: components["schemas"]["LearnerLessonStatus"];
            required: boolean;
            available: boolean;
            /** @description Unlock date of a locked lesson in a dated program; null when open or self-paced. */
            opens_on: string | null;
            /** @description The learner can act on it now (LearnerProgress#actionable?). False while the enrollment is paused or ended, and in the library. */
            todo: boolean;
            /** @description The block a Redo was requested on, for a #block- anchor. */
            redo_block_id: number | null;
            module_id: number;
            group_key: string | null;
            /** @description Included only when the cohort has learner-chosen pace on: the lesson's milestone date. */
            due_on?: string | null;
            submission_window?: components["schemas"]["SubmissionWindowStatus"];
            /** @description Present on staff course outline reads with include_unassigned=true. False when the lesson is in the cohort curriculum but not assigned to this learner. */
            assigned?: boolean;
        };
        /** @description Counted lessons and how many are complete, by LearnerProgress.lesson_counts. */
        CourseOutlineCounts: {
            completed_lessons: number;
            total_lessons: number;
        };
        CourseOutlineGroup: {
            key: string;
            /** @description "Week 3" in programs, "Part 2 · lessons 21–40" in a split self-paced section, null for a single group. */
            label: string | null;
            week: number | null;
            opens_on: string | null;
            available: boolean;
            /** @description Holds the next lesson; Learn opens it. */
            current: boolean;
            /** @description The program week that opened most recently. */
            this_week: boolean;
            counts: components["schemas"]["CourseOutlineCounts"] | null;
            lessons: components["schemas"]["CourseOutlineLesson"][];
        };
        CourseOutlineModule: {
            id: number;
            name: string;
            number: number;
            available: boolean;
            counts: components["schemas"]["CourseOutlineCounts"] | null;
            groups: components["schemas"]["CourseOutlineGroup"][];
        };
        /** @description One course outline for every delivery mode (CourseOutline): the redesigned Learn page. Statuses, counts and the next lesson come from LearnerProgress. */
        CourseOutline: {
            /** @enum {string} */
            mode: "program" | "self_paced" | "library";
            cohort: {
                id: number;
                name: string;
                cohort_type: string;
                course_delivery: string;
            };
            course_title: string;
            enrollment_status: string;
            paused_since: string | null;
            read_only: boolean;
            counts: components["schemas"]["CourseOutlineCounts"] | null;
            course_week: {
                current: number;
                total: number;
            } | null;
            lesson_count: number;
            next_lesson: components["schemas"]["CourseOutlineNextLesson"] | null;
            current_group_key: string | null;
            filters: {
                todo: number;
                redo: number;
            };
            modules: components["schemas"]["CourseOutlineModule"][];
            /** @description Included only when the cohort has learner-chosen pace on (W9.1): the learner's own start, chosen pace and firm final date. */
            personal_pace?: {
                starts_on: string | null;
                weeks: number | null;
                ends_on: string | null;
                /** @description The plan is a chosen pace with a final project, so its end date is the final project's due date. */
                final_project: boolean;
            };
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
            support_expires_at?: null | string;
            /** Format: date-time */
            support_expires_if_opened_now?: string;
        };
        CourseOutlineResponse: {
            outline: components["schemas"]["CourseOutline"];
        };
        /** @description LearnerProgress continuation, completion and course reading order for the new student experience. */
        LessonNavigation: {
            number: number;
            total: number;
            previous: {
                id: number;
                title: string;
                module_id: number;
            } | null;
            next: {
                id: number;
                title: string;
                module_id: number;
            } | null;
            next_module: boolean;
            course_complete: boolean;
            counts: {
                completed_lessons: number;
                total_lessons: number;
            };
            manual_block_ids: number[];
            next_redo: boolean;
            /** @description Present when the course has certificates enabled or the enrollment has an active certificate. */
            course_completion?: components["schemas"]["CourseCompletionResponse"];
            /** @description For a course with a review option: whether any of the learner's work in the course is waiting for a review the course includes. */
            awaiting_review?: boolean;
        };
        /** @description A person named on a learner page: only an id and a name. */
        PersonName: {
            id: number;
            full_name: string;
        };
        /** @description One latest attempt in My work, from LearnerProgress (redo_submissions, awaiting_review_submissions, graded_submissions). */
        MyWorkItem: {
            submission_id: number;
            /** @enum {string} */
            status: "redo" | "waiting" | "graded" | "submitted";
            cohort_id: number;
            lesson_id: number;
            content_block_id: number;
            lesson_title: string;
            block_title: string;
            module_name: string | null;
            /** @description Curriculum week in a dated program; null when self-paced or in the library. */
            week: number | null;
            attempt: number;
            grade: string | null;
            /** @description Markdown. Null while waiting for review. */
            feedback: string | null;
            submitted_at: string;
            graded_at: string | null;
            grader: components["schemas"]["PersonName"] | null;
            submission_type: string | null;
            submissions_closed: boolean;
            /** @description A redo the learner can resubmit here now: active enrollment, the lesson open to them, an open window and a submission form. */
            can_resubmit: boolean;
            /** @description Who Ask about this feedback messages: the grader while reachable, else the cohort contact. Null (and always null while waiting) means no action. */
            ask_to: components["schemas"]["PersonName"] | null;
            /**
             * Format: date
             * @description The Guam calendar date for instructor feedback, when a review target is set.
             */
            expected_review_on?: string;
            /**
             * Format: date-time
             * @description End of the target business day in Guam.
             */
            expected_review_by?: string;
            course_review_included?: boolean;
        };
        /** @description A learner's submitted work in one cohort (MyWork): redos, work waiting for review, and graded work. */
        MyWork: {
            cohort: {
                id: number;
                name: string;
            };
            read_only: boolean;
            review_response_time: string;
            reviewer: components["schemas"]["PersonName"] | null;
            /** @description Each count is its list's length. */
            counts: {
                needs_you: number;
                waiting: number;
                graded: number;
            };
            needs_you: components["schemas"]["MyWorkItem"][];
            waiting: components["schemas"]["MyWorkItem"][];
            graded: components["schemas"]["MyWorkItem"][];
            /** @description Someone the learner can message about the course now (StaffContact): the reviewer if reachable, else another current instructor. Null hides message actions. */
            contact: components["schemas"]["PersonName"] | null;
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
            submitted?: components["schemas"]["MyWorkItem"][];
        };
        MyWorkResponse: {
            my_work: components["schemas"]["MyWork"];
        };
        /** @description A redo with its feedback (MyWorkItem plus kind). */
        StudentTodayRedo: {
            submission_id: number;
            /** @enum {string} */
            status: "redo" | "waiting" | "graded";
            cohort_id: number;
            lesson_id: number;
            content_block_id: number;
            lesson_title: string;
            block_title: string;
            module_name: string | null;
            /** @description Curriculum week in a dated program; null when self-paced or in the library. */
            week: number | null;
            attempt: number;
            grade: string | null;
            /** @description Markdown. Null while waiting for review. */
            feedback: string | null;
            submitted_at: string;
            graded_at: string | null;
            grader: components["schemas"]["PersonName"] | null;
            submission_type: string | null;
            submissions_closed: boolean;
            /** @description A redo the learner can resubmit here now (active enrollment, open window, a submission form). */
            can_resubmit: boolean;
            /** @constant */
            kind: "redo";
            /** @description Who Ask about this feedback messages: the grader while reachable, else the cohort contact. Null (and always null while waiting) means no action. */
            ask_to: components["schemas"]["PersonName"] | null;
            course_review_included?: boolean;
        };
        /** @description A staff reply to the learner's help request whose notification is unread. */
        StudentTodayHelpAnswer: {
            /** @constant */
            kind: "help_answer";
            help_request_id: number;
            notification_id: number;
            context_label: string;
            /** @description The lesson with the request's dialog open (help_request=:id). */
            path: string;
            replied_by: components["schemas"]["PersonName"] | null;
            replied_at: string | null;
            excerpt: string;
            resolved: boolean;
        };
        /** @description The newest unread message from staff in one of the learner's conversations for this cohort. */
        StudentTodayMessage: {
            /** @constant */
            kind: "message";
            message_id: number;
            direct_conversation_id: number;
            author: components["schemas"]["PersonName"];
            excerpt: string;
            sent_at: string;
        };
        StudentTodayLesson: {
            lesson_id: number;
            title: string;
            kind: components["schemas"]["LessonKind"];
            due_on: string | null;
            available: boolean;
            status: components["schemas"]["LearnerLessonStatus"];
            submitted_without_review?: boolean;
        };
        /** @description The redesigned student Today (StudentToday). Every status, count and next step comes from LearnerProgress. */
        StudentToday: {
            /** @enum {string} */
            mode: "program" | "self_paced" | "library";
            read_only: boolean;
            paused: boolean;
            course_week: {
                current: number;
                total: number;
            } | null;
            counts: components["schemas"]["CourseOutlineCounts"] | null;
            next_lesson: {
                id: number;
                title: string;
                kind: components["schemas"]["LessonKind"];
                module_id: number;
                module_name: string;
                week: number | null;
                number: number;
                position: number;
                module_lesson_count: number;
                status: components["schemas"]["LearnerLessonStatus"];
                submission_window?: components["schemas"]["SubmissionWindowStatus"];
            } | null;
            this_week: {
                total: number;
                completed: number;
                ends_on: string;
            } | null;
            pace: components["schemas"]["LearnerPaceSummary"];
            catch_up_plan: {
                title: string;
                target_date: string | null;
                agreed_at: string;
                agreed_by: components["schemas"]["PersonName"] | null;
                remaining_count: number;
                items: components["schemas"]["StudentTodayLesson"][];
            } | null;
            /** @description Every redo, unread help answer and conversation with an unread staff message; count equals items. */
            needs_you: {
                count: number;
                items: (components["schemas"]["StudentTodayRedo"] | components["schemas"]["StudentTodayHelpAnswer"] | components["schemas"]["StudentTodayMessage"])[];
            };
            /** @description count is every submission waiting for review (My work's Waiting count); items are the first five. */
            waiting: {
                count: number;
                items: components["schemas"]["MyWorkItem"][];
            };
            recently_graded: components["schemas"]["MyWorkItem"][];
            reviews_count: number;
            /** @description Every help request still waiting for a first reply (count equals items). Empty when help requests are off. */
            questions: {
                count: number;
                items: {
                    id: number;
                    status: components["schemas"]["HelpRequestStatus"];
                    context_label: string;
                    message: string;
                    created_at: string;
                    path: string;
                }[];
            };
            next_session: components["schemas"]["OfficeHourOccurrence"] | null;
            reviewer: components["schemas"]["PersonName"] | null;
            review_response_time: string;
            support: {
                /** @enum {string} */
                mode: "guided_help" | "course_question" | "none";
                live_support: boolean;
                ends_on: string | null;
                ended: boolean;
                support_expires_at?: null | string;
                /** Format: date-time */
                support_expires_if_opened_now?: string;
            };
            recently_added: {
                id: number;
                title: string;
                kind: components["schemas"]["LessonKind"];
            }[];
            /** @description Someone the learner can message now (StaffContact). Null hides every message action. */
            contact: components["schemas"]["PersonName"] | null;
            /** @description Offer Ask for a catch-up plan: an active program enrollment, learning plans on and a reachable contact. */
            can_ask_for_plan: boolean;
            /** @description Enrollment welcome is undismissed and LearnerProgress has no completed lessons or submissions. */
            first_run?: boolean;
            continue_watching?: {
                title: string;
                path: string;
            } | null;
            /** @description Included only when the cohort has learner-chosen pace on (W9.1); other cohorts' Today is unchanged. */
            personal_pace?: components["schemas"]["PersonalPace"];
            /** @description Present when the course has certificates enabled or the enrollment has an active certificate. */
            course_completion?: components["schemas"]["CourseCompletionResponse"];
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
            submitted_count?: number;
        };
        CourseReceiptResponse: {
            /** Format: uri */
            url: string;
        };
        SubmissionAuditBlock: {
            id: number;
            title: string | null;
            body: string | null;
            lesson_id: number;
            lesson_title: string;
            module_id: number;
            module_name: string;
            curriculum_id: number;
            curriculum_name: string;
            completed_learners: number;
            suggested_type: string | null;
            content_digest: string;
            cohort_submissions: {
                id: number;
                name: string;
                submission_type: string;
            }[];
            completion_impact: components["schemas"]["LessonCompletionImpact"];
        };
        SubmissionAuditResponse: {
            blocks: components["schemas"]["SubmissionAuditBlock"][];
        };
        SubmissionAuditReviewResponse: {
            reviewed_by_id: number;
            reviewed_at: string;
        };
        SubmissionAuditConflictResponse: {
            /** @constant */
            error: "This block changed. Reload the audit before reviewing it.";
        };
        LessonCompletionImpact: {
            completed_learners: number;
            cohorts: {
                id: number;
                name: string;
                completed_learners: number;
            }[];
            /** @description Distinct completed learners across cohorts the viewer cannot see. Omitted when all affected cohorts are visible; no hidden cohort identifiers or names are returned. */
            other_cohorts_completed_learners?: number;
        };
        SubmissionAudit400Response: {
            error: string;
        };
        SubmissionAudit422Response: {
            error: string;
        };
        /** @description A person's community-safety counts for admins: reports about them (and how many are still pending or reviewing), reports they filed, people they blocked and people who blocked them. Counts, never report details. */
        PersonSafety: {
            reports_about: number;
            open_reports_about: number;
            reports_by: number;
            blocks_made: number;
            blocked_by: number;
        };
        /** @description A return plan (stored as a recovery plan) for one enrollment, for staff in its cohort. */
        RecoveryPlanDetail: {
            /** @constant */
            type: "recovery_plan";
            id: number;
            /** @enum {unknown} */
            source: "restart" | "extended_absence" | "manual";
            /** @enum {unknown} */
            status: "active" | "completed" | "canceled";
            target_pace: string;
            required_scope: string;
            optional_scope: string | null;
            check_in_cadence: string;
            /** Format: date-time */
            next_check_in_at: string;
            /** Format: date-time */
            last_check_in_at: string | null;
            check_in_due: boolean;
            outcome: string | null;
            /** Format: date-time */
            completed_at: string | null;
            /** Format: date-time */
            created_at: string;
            /** Format: date-time */
            updated_at: string;
            cohort: components["schemas"]["RecordDetailCohort"];
            student: components["schemas"]["RecordDetailPerson"];
            enrollment_status: string;
            owner: {
                id: number;
                name: string;
                /** @description False when the owner no longer teaches the cohort (or is an unaccepted invite), so the plan needs a new owner. */
                valid: boolean;
            };
            created_by: components["schemas"]["RecordDetailPerson"];
            /** @description The viewer teaches the cohort (or is an admin), so the Support tab lets them edit the plan and add check-ins. */
            can_edit: boolean;
            follow_up: {
                id: number;
                status: string;
                severity: string;
                /** Format: date-time */
                created_at: string;
            } | null;
            restart: {
                id: number;
                /** Format: date-time */
                created_at: string;
            } | null;
            check_ins_count: number;
            /** @description The newest 20 check-ins, newest first. */
            check_ins: {
                id: number;
                body: string;
                author: components["schemas"]["RecordDetailPerson"];
                /** Format: date-time */
                created_at: string;
                /** Format: date-time */
                next_check_in_at: string | null;
            }[];
        };
        /** @description One community report on Safety, for admins. */
        ContentReportDetail: {
            /** @constant */
            type: "content_report";
            id: number;
            /** @enum {unknown} */
            reason: "harassment" | "spam" | "inappropriate_content" | "safety_concern" | "other";
            details: string | null;
            /** @enum {unknown} */
            status: "pending" | "reviewing" | "actioned" | "dismissed";
            /** Format: date-time */
            created_at: string;
            /** Format: date-time */
            resolved_at: string | null;
            reporter: {
                id: number;
                name: string;
                /**
                 * @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise.
                 * @enum {unknown}
                 */
                role: "student" | "instructor" | "admin" | "observer" | null;
                archived: boolean;
            };
            reported_user: {
                id: number;
                name: string;
                /**
                 * @description The person's role in the selected school while schools are activated (null without a membership there); the account role otherwise.
                 * @enum {unknown}
                 */
                role: "student" | "instructor" | "admin" | "observer" | null;
                archived: boolean;
            };
            reviewed_by: components["schemas"]["RecordDetailPerson"] | null;
            message: {
                id: number;
                /** @description The reported message, cut to 500 characters, as Safety quotes it. */
                body: string;
                /** Format: date-time */
                created_at: string;
                deleted: boolean;
                /** @description A reply in a thread. */
                reply: boolean;
                attachments_count: number;
                conversation: components["schemas"]["ContentReportConversation"];
            } | null;
            reporter_safety: components["schemas"]["PersonSafety"];
            reported_user_safety: components["schemas"]["PersonSafety"];
            other_reports_count: number;
            /** @description The newest five other reports about the same person. */
            other_reports: {
                id: number;
                reason: string;
                status: string;
                /** Format: date-time */
                created_at: string;
                reporter: components["schemas"]["RecordDetailPerson"];
            }[];
            /** @description Blocks between the reporter and the reported person, either way. */
            blocks_between: {
                blocker_id: number;
                blocked_user_id: number;
                /** Format: date-time */
                created_at: string;
            }[];
            resolution_note?: string | null;
        };
        /** @description A self-paced course offering and its purchases, for admins. */
        OfferingDetail: {
            /** @constant */
            type: "offering";
            /** @description The self-paced cohort's id. */
            id: number;
            title: string;
            public_slug: string | null;
            checkout_enabled: boolean;
            price_cents: number | null;
            access_months: number | null;
            support_weeks: number | null;
            support_instructor: components["schemas"]["RecordDetailPerson"] | null;
            curriculum: {
                id: number;
                name: string;
            } | null;
            cohort: components["schemas"]["RecordDetailCohort"];
            purchases_count: number;
            status_counts: {
                paid: number;
                pending: number;
                refunded: number;
                disputed: number;
                failed: number;
                expired: number;
            };
            paid_cents: number;
            enrolled_count: number;
            /** @description Pass as purchases_before for the next page; null on the last page. */
            purchases_next_before: number | null;
            /** @description Up to 25 purchases, newest first. */
            purchases: {
                id: number;
                /** @enum {unknown} */
                status: "paid" | "pending" | "refunded" | "disputed" | "failed" | "expired";
                /** @enum {unknown} */
                checkout_state: "paid" | "pending" | "refunded" | "disputed" | "failed" | "expired" | "starting" | "setup_failed" | "needs_attention" | "processing" | "needs_help";
                price_cents: number | null;
                access_months: number | null;
                support_weeks: number | null;
                /** Format: date-time */
                created_at: string;
                /** Format: date-time */
                updated_at: string;
                buyer: {
                    id: number;
                    name: string;
                    email: string;
                };
                enrollment: {
                    id: number;
                    status: string;
                } | null;
                over_capacity: boolean;
                attempts?: {
                    reference: string;
                    outcome: string;
                    session_id: string | null;
                    intent_id: string | null;
                    terms_version: string | null;
                    created_at: string;
                    expires_at: string | null;
                    grants_access: boolean;
                }[];
                alerts?: {
                    id: number;
                    message: string;
                    resolved_at: string | null;
                    reviewable: boolean;
                    resolution_note: string | null;
                    resolved_by_id?: number | null;
                    intent_id?: string | null;
                }[];
            }[];
            unlisted: boolean;
            seat_limit: number | null;
            seats_taken: number;
            seats_remaining: number | null;
            sold_out: boolean;
            occupied_enrollments_count?: number;
            pending_checkouts_count?: number;
        };
        /** @description The curriculum a course package was already imported as. */
        CoursePackageCurriculum: {
            id: number;
            name: string;
            revision: string | null;
        };
        /** @description A cohort using a package's curriculum. */
        CoursePackageCohort: {
            id: number;
            name: string;
            status: string;
            course_delivery: string;
            /** @description A self-paced cohort with public checkout switched on. */
            on_sale: boolean;
        };
        /** @description What importing a course package would do. Writes nothing. */
        CoursePackagePreview: {
            key: string;
            revision: string;
            title: string;
            modules: number;
            lessons: number;
            blocks: number;
            existing_curriculum_id: number | null;
            unchanged: boolean;
            status: string;
            assigned: boolean;
            /** @description The curriculum this package already updates, or null for a new package. */
            curriculum: components["schemas"]["CoursePackageCurriculum"] | null;
            /** @description Cohorts using that curriculum, earliest first; empty for a new package. */
            cohorts: components["schemas"]["CoursePackageCohort"][];
            /** @description Exercise blocks whose declared study_helper setting would be skipped on import because an import never moves a block away from no_ai_help or from hints_on back to not_set. */
            skipped_study_helper_changes: components["schemas"]["CoursePackageSkippedStudyHelperChange"][];
            /** @description The package's study_helper_final_project block when the course already marks a different block. The import keeps that mark and skips the package's. */
            skipped_final_project_mark: components["schemas"]["CoursePackageSkippedFinalProjectMark"] | null;
        };
        CoursePackageSkippedStudyHelperChange: {
            lesson_key: string;
            lesson_title: string;
            block_key: string;
            block_title: string;
            /** @enum {string} */
            current: "not_set" | "hints_on" | "no_ai_help";
            /** @enum {string} */
            requested: "not_set" | "hints_on" | "no_ai_help";
        };
        CoursePackageSkippedFinalProjectMark: {
            lesson_key: string;
            lesson_title: string;
            block_key: string;
            block_title: string;
            marked_lesson_id: number;
            marked_lesson_title: string;
            marked_block_title: string;
        };
        /** @description The parts that make up a study helper version set. A change to any part needs a new gate record. */
        StudyHelperVersionSet: {
            model_id: string;
            prompt_version: string;
            teaching_guide_version: string;
            reply_check_version: string;
            helper_logic_version: string;
        };
        /** @description One count from the gate report and what it is out of (count <= denominator). */
        StudyHelperGateReportMeasure: {
            key: string;
            count: number;
            denominator: number;
        };
        /** @description The gate report as data: counts with their denominators, plus any other keys the evaluation sends (kept as sent, at most 64 KB). */
        StudyHelperGateReport: {
            measures: components["schemas"]["StudyHelperGateReportMeasure"][];
        } & {
            [key: string]: unknown;
        };
        /** @description A fixture exercise and the fingerprint of the protected text (staff solution and Stuck? boxes) the gate tested. */
        StudyHelperGateFixture: {
            content_block_id: number;
            fingerprint: string;
            fingerprint_version: number;
        };
        StudyHelperGateRecordInput: {
            version_set: components["schemas"]["StudyHelperVersionSet"];
            report: components["schemas"]["StudyHelperGateReport"];
            /**
             * Format: date-time
             * @description When the owner approved the gate result. Not in the future.
             */
            approved_at: string;
            fixtures: components["schemas"]["StudyHelperGateFixture"][];
        };
        StudyHelperGateRecord: {
            id: number;
            curriculum_id: number;
            version_set: components["schemas"]["StudyHelperVersionSet"];
            version_set_digest: string;
            /** @description True when this record is for the version set the server runs. */
            current: boolean;
            report: components["schemas"]["StudyHelperGateReport"];
            /** Format: date-time */
            approved_at: string;
            recorded_by_user_id: number | null;
            /** Format: date-time */
            created_at: string;
            fixtures: components["schemas"]["StudyHelperGateFixture"][];
        };
        StudyHelperGateRecordResponse: {
            gate_record: components["schemas"]["StudyHelperGateRecord"];
        };
        /** @description A block named by a study helper refusal, with why. */
        StudyHelperCourseBlockProblem: {
            id: number;
            title: string | null;
            lesson_id: number;
            lesson_title: string | null;
            /** @enum {string} */
            reason: "protected_block_missing_solution" | "final_project_not_no_ai_help" | "fixture_not_exercise" | "fixture_changed";
        };
        StudyHelperGateRecordRefusal: {
            /** @description Plain-language reason, naming the blocks. */
            error: string;
            /** @enum {string} */
            code: "course_not_protected" | "version_set_not_running" | "invalid_version_set" | "invalid_report" | "invalid_approved_at" | "invalid_fixtures" | "fingerprint_version_not_running" | "fixture_not_in_course" | "fixture_not_exercise" | "fixture_changed" | "already_recorded" | "no_school";
            reasons?: ("protected_block_missing_solution" | "final_project_not_no_ai_help")[];
            blocks?: components["schemas"]["StudyHelperCourseBlockProblem"][];
        };
        StudyHelperGateRecordsResponse: {
            curriculum_id: number;
            running_version_set: components["schemas"]["StudyHelperVersionSet"];
            running_version_set_digest: string;
            /** @description The fingerprint version fixtures must use. */
            fingerprint_version: number;
            /** @description Whether cohorts on this course could use the helper now: a gate record for the running version set and complete protection. */
            readiness: {
                ok: boolean;
                reasons: ("no_gate_record" | "protected_block_missing_solution" | "final_project_not_no_ai_help" | "worrying_text_pending")[];
                blocks: components["schemas"]["StudyHelperCourseBlockProblem"][];
            };
            /** @description The block marked as the course's final project in a published lesson, or null when none is marked. */
            final_project_block: {
                id: number;
                title: string | null;
                lesson_id: number;
                /** @enum {string} */
                study_helper_setting: "not_set" | "hints_on" | "no_ai_help";
            } | null;
            gate_records: components["schemas"]["StudyHelperGateRecord"][];
        };
        StudyHelperBlockCheckInput: {
            /** @description A Hints on exercise or code challenge of this course with a staff solution. */
            content_block_id: number;
            version_set: components["schemas"]["StudyHelperVersionSet"];
            /** @description The block's fingerprint as the runner tested it (staff solution and the body from the first details box on). */
            fingerprint: string;
            fingerprint_version: number;
            passed: boolean;
            report: components["schemas"]["StudyHelperGateReport"];
        };
        StudyHelperBlockCheck: {
            id: number;
            curriculum_id: number;
            content_block_id: number;
            /**
             * @description block_check: recorded here. gate_fixture: a fixture exercise of a gate record, written with it.
             * @enum {string}
             */
            kind: "block_check" | "gate_fixture";
            version_set_digest: string;
            fingerprint: string;
            fingerprint_version: number;
            /** @description True when this row is for the version set and fingerprint version the server runs. */
            current: boolean;
            passed: boolean;
            /** @description The check's report as sent. Empty for gate fixture rows, whose report is the gate record's. */
            report: {
                [key: string]: unknown;
            };
            recorded_by_user_id: number | null;
            /** Format: date-time */
            recorded_at: string;
        };
        StudyHelperBlockCheckResponse: {
            block_check: components["schemas"]["StudyHelperBlockCheck"];
        };
        StudyHelperBlockCheckBlock: {
            id: number;
            title: string | null;
            lesson_id: number;
            lesson_title: string | null;
            /** @description The block's current fingerprint, to compare with what the runner tests. */
            fingerprint: string;
            /**
             * @description passed: a passing check matches the current fingerprint. not_yet_checked: no passing check under the running version set, so the panel is paused. answer_changed: passing checks exist but none matches, so the panel is paused until a rerun.
             * @enum {string}
             */
            status: "passed" | "not_yet_checked" | "answer_changed";
        };
        StudyHelperBlockChecksResponse: {
            curriculum_id: number;
            running_version_set: components["schemas"]["StudyHelperVersionSet"];
            running_version_set_digest: string;
            fingerprint_version: number;
            blocks: components["schemas"]["StudyHelperBlockCheckBlock"][];
            block_checks: components["schemas"]["StudyHelperBlockCheck"][];
        };
        StudyHelperBlockCheckRefusal: {
            /** @description Plain-language reason. */
            error: string;
            /** @enum {string} */
            code: "version_set_not_running" | "invalid_version_set" | "invalid_block" | "invalid_fingerprint" | "fingerprint_version_not_running" | "invalid_passed" | "invalid_report" | "block_not_in_course" | "block_not_hints_on" | "block_missing_solution" | "block_changed" | "already_recorded" | "no_school";
            blocks: {
                id: number;
                title: string | null;
                lesson_id: number;
                lesson_title: string | null;
                /** @enum {string} */
                reason: "block_not_hints_on" | "block_missing_solution" | "block_changed";
            }[];
        };
        StudyHelperFinalProjectMarkInput: {
            marked: boolean;
        };
        StudyHelperFinalProjectMarkResponse: {
            content_block: {
                id: number;
                study_helper_final_project: boolean;
            };
            /** @description Other blocks in the course whose final-project mark this request cleared. */
            cleared_block_ids: number[];
        };
        CourseReviewWorkBlockSummary: {
            id: number;
            title: string;
            lesson_id: number;
            lesson_title: string;
        };
        CourseReviewWorkMarkInput: {
            marked: boolean;
            move?: boolean;
            /** @description With move: the block currently marked, as staff were shown it. If the mark has moved since, the request is refused with 409 naming the block marked now. */
            replace_block_id?: number;
        };
        CourseReviewWorkMarkResponse: {
            content_block: {
                id: number;
                course_review_work: boolean;
            };
            /** @description Other blocks in the curriculum whose course review mark this request cleared. */
            cleared_block_ids: number[];
        };
        CourseReviewWorkMarkConflict: {
            error: string;
            /** @enum {string} */
            code: "course_review_work_already_marked";
            current_block: components["schemas"]["CourseReviewWorkBlockSummary"];
        };
        /** @description The hint helper's first-use disclosure and whether this learner accepted the current version. */
        StudyHelperDisclosure: {
            /** @description The disclosure version. Accepting it is recorded once per learner, school and version. */
            version: string;
            /** @description The first-use disclosure, listing what each message sends. */
            text: string;
            /** @description The one-line reminder shown under the message box after acceptance. */
            reminder: string;
            acknowledged: boolean;
        };
        /** @description A message the learner sees in their own conversation. Staff-only messages are never included. */
        StudyHelperMessage: {
            id: number;
            /** @enum {string} */
            role: "student" | "assistant";
            /** @description student for the learner's message; reply for the helper's checked reply; corrective for the checked reply written again after the check blocked the first one; fallback for the fixed reply shown when the check blocked both; worrying_fixed for the fixed text with a crisis line shown in place of a hint when a message is worrying. */
            kind: string;
            /** Format: date-time */
            created_at: string;
            body: string | null;
            /** @description True once the content has passed its retention; body is then null. */
            expired: boolean;
            /** @description On the learner's own message: the kinds of thing the screen removed from the message or its code before sending, never the text. Empty otherwise. */
            redacted: ("secret" | "url" | "email" | "raw_id" | "handle" | "full_name")[];
        };
        StudyHelperThread: {
            id: number;
            messages: components["schemas"]["StudyHelperMessage"][];
            /** @description The conversation is at the hand-off step (step 4), where the panel makes Ask Leon prominent. */
            at_handoff: boolean;
        };
        StudyHelperPanelResponse: {
            /** @description Whether the learner may send to the helper on this exercise now. The server rechecks on every send. */
            available: boolean;
            disclosure: components["schemas"]["StudyHelperDisclosure"];
            /** @description The longest message, in characters. */
            message_max: number;
            thread: components["schemas"]["StudyHelperThread"] | null;
            /** @description The learner's other conversations on this exercise, newest first. thread is the latest. */
            earlier_threads: components["schemas"]["StudyHelperThreadSummary"][];
            limits: components["schemas"]["StudyHelperLimits"];
            /** @description Null unless the learner could ask about this exercise now: enrolled in the cohort with active guided help or self-paced course questions, on an exercise of the cohort's course that the lesson page lets them read. */
            ask_leon: components["schemas"]["StudyHelperAskLeonPrefill"] | null;
        };
        /** @description The learner's hint messages today and any limit reached, with the support line to show beside it. It never carries amounts: a learner never sees money. */
        StudyHelperLimits: {
            /**
             * @description open: the learner may send. daily_limit: today's messages are used; they come back at resets_at. budget_stop: the school's monthly cap is reached; the helper is back on resumes_on. The message box stays usable in every state.
             * @enum {string}
             */
            state: "open" | "daily_limit" | "budget_stop";
            /** @description Today's messages at the cohort's effective limit: 30, or a test cohort's lower limit. */
            daily_limit: number;
            /** @description Messages left today. The panel shows the count when 5 or fewer are left. */
            remaining_today: number;
            /**
             * Format: date-time
             * @description The next midnight in the school's time zone, when today's messages reset.
             */
            resets_at: string;
            /** @description For budget_stop: the first day of the school's next month, when the helper is back. Otherwise null. */
            resumes_on: string | null;
            /** @description The support line for the learner's enrollment. */
            support: {
                /**
                 * @description available: ask the instructor. ended: instructor support ended on ended_on, with no promise of a reply. unavailable: instructor help isn't available for this course right now.
                 * @enum {string}
                 */
                mode: "available" | "ended" | "unavailable";
                /** @description For available: who to ask, by the lesson page's instructor rule. Null means your instructor. */
                instructor_first_name: string | null;
                /** @description For ended: the day instructor support ended, in the school's time zone. Otherwise null. */
                ended_on: string | null;
                /** @description For ended: the day the enrollment's course access ends in the school's time zone, or null when access has no end date. Otherwise null. */
                access_ends_on: string | null;
                /** @description For available: where Ask Leon goes. help_request: a help request in the Support queue (guided help). course_question: a message to the support instructor (self-paced). Otherwise null. */
                route: ("help_request" | "course_question") | null;
            };
        };
        StudyHelperDisclosureAckRequest: {
            version: string;
        };
        StudyHelperDisclosureAckResponse: {
            disclosure: components["schemas"]["StudyHelperDisclosure"];
        };
        StudyHelperDisclosureChanged: {
            error: string;
            /** @enum {string} */
            code: "disclosure_changed";
            disclosure: components["schemas"]["StudyHelperDisclosure"];
        };
        /** @description One of the learner's earlier conversations on the exercise, to reopen. */
        StudyHelperThreadSummary: {
            id: number;
            /** Format: date-time */
            started_at: string;
            /** Format: date-time */
            last_message_at: string;
            /** @description Messages the learner saw, theirs and the helper's. */
            message_count: number;
        };
        StudyHelperThreadResponse: {
            thread: components["schemas"]["StudyHelperThread"];
        };
        /**
         * @description blocked_reply: a model reply the learner never saw (blocked, malformed, discarded); reached_step_4: the conversation reached the hand-off step; repeated_answer_requests: three or more requests for the answer in the conversation; many_new_threads: the learner's third or later new conversation on the exercise that day; worrying: a worrying message, which alerts the platform owner; ask_leon: the learner asked for a person.
         * @enum {string}
         */
        StudyHelperConversationFlagKind: "blocked_reply" | "reached_step_4" | "repeated_answer_requests" | "many_new_threads" | "worrying" | "ask_leon";
        StudyHelperConversationLearner: {
            id: number;
            full_name: string;
        };
        StudyHelperConversationExercise: {
            content_block_id: number;
            title: string;
            lesson_id: number;
            lesson_title: string;
        };
        /** @description One row of a cohort's hint helper conversations list. */
        StudyHelperConversationSummary: {
            id: number;
            learner: components["schemas"]["StudyHelperConversationLearner"];
            exercise: components["schemas"]["StudyHelperConversationExercise"];
            /** Format: date-time */
            started_at: string;
            /** Format: date-time */
            last_message_at: string;
            /** @description Every message in the conversation, including those kept for staff. */
            message_count: number;
            /** @description The highest hint step reached: 0 ask, 1 small hint, 2 bigger hint, 3 tiny example, 4 hand-off. */
            highest_step: number;
            /** @description Each kind of flag the conversation has, once. */
            flags: components["schemas"]["StudyHelperConversationFlagKind"][];
        };
        /** @description How many of the cohort's conversations each filter shows. */
        StudyHelperConversationFilterCounts: {
            flagged: number;
            blocked_reply: number;
            reached_step_4: number;
            repeated_answer_requests: number;
            many_new_threads: number;
            worrying: number;
            ask_leon: number;
        };
        StudyHelperConversationsResponse: {
            conversations: components["schemas"]["StudyHelperConversationSummary"][];
            page: number;
            per_page: number;
            /** @description Conversations matching the filter. */
            total_count: number;
            filter_counts: components["schemas"]["StudyHelperConversationFilterCounts"];
        };
        StudyHelperConversationCodeFile: {
            path: string;
            content: string;
        };
        StudyHelperConversationCodeRun: {
            at: string | null;
            /** @enum {string} */
            status: "ok" | "error";
            output: string;
        };
        /** @description The learner's code as it was sent, after the screen. */
        StudyHelperConversationCodeCard: {
            /** @enum {string} */
            source: "paste" | "handoff";
            files: components["schemas"]["StudyHelperConversationCodeFile"][];
            run: components["schemas"]["StudyHelperConversationCodeRun"] | null;
        };
        /** @description One message in the staff view of a conversation. Staff-only messages are included and marked. */
        StudyHelperConversationMessage: {
            id: number;
            /** @enum {string} */
            role: "student" | "assistant";
            /** @enum {string} */
            kind: "student" | "reply" | "corrective" | "fallback" | "worrying_fixed" | "blocked" | "malformed" | "discarded_worrying" | "suppressed" | "discarded_late";
            /**
             * @description staff_only: the learner never saw it.
             * @enum {string}
             */
            visibility: "student" | "staff_only";
            staff_label: string | null;
            /** Format: date-time */
            created_at: string;
            body: string | null;
            /** @description True once the content has passed its retention; body and code_card are then null. */
            expired: boolean;
            ladder_step: number;
            /** @description The learner's message brought an error the helper hadn't read on this exercise. */
            error_turn: boolean;
            turn_status: string | null;
            /** @description On the learner's message: the kinds of thing the screen removed before sending, never the text. */
            redacted: ("secret" | "url" | "email" | "raw_id" | "handle" | "full_name")[];
            code_card: components["schemas"]["StudyHelperConversationCodeCard"] | null;
            version_set: components["schemas"]["StudyHelperVersionSet"];
        };
        /** @description Where the platform owner's alert for a worrying flag is. */
        StudyHelperConversationAlert: {
            /**
             * @description in_app_only: inside the learner's 12-hour alert limit; pending: retrying push and email; delivered; failed: not delivered.
             * @enum {string}
             */
            state: "in_app_only" | "pending" | "delivered" | "failed";
            attempts: number;
            last_error: string | null;
        };
        StudyHelperConversationFlag: {
            id: number;
            kind: components["schemas"]["StudyHelperConversationFlagKind"];
            message_id: number | null;
            /** Format: date-time */
            created_at: string;
            alert: components["schemas"]["StudyHelperConversationAlert"] | null;
        };
        /** @description The staff view of one hint helper conversation: every turn in order. */
        StudyHelperConversation: {
            id: number;
            cohort: {
                id: number;
                name: string;
            };
            learner: components["schemas"]["StudyHelperConversationLearner"];
            exercise: components["schemas"]["StudyHelperConversationExercise"];
            /** Format: date-time */
            started_at: string;
            /** Format: date-time */
            last_message_at: string;
            /** @description False until the conversation holds a message the learner saw. */
            learner_visible: boolean;
            ladder_step: number;
            highest_step: number;
            answer_request_count: number;
            flags: components["schemas"]["StudyHelperConversationFlag"][];
            messages: components["schemas"]["StudyHelperConversationMessage"][];
        };
        /** @description A hint helper conversation linked to a help request by Ask Leon. */
        HelpRequestConversationLink: {
            /** @description The link's id: open the conversation at /api/v1/study_helper/help_request_links/{id}. */
            id: number;
            /** Format: date-time */
            linked_at: string;
            /** @description Linked by a later Ask Leon, which added the learner's follow-up, rather than by the one that created the request. */
            from_follow_up: boolean;
            /**
             * @description available: the reader may open it. expired: the conversation has expired or been deleted; nothing of it is kept.
             * @enum {string}
             */
            state: "available" | "expired";
        };
        /** @description What Ask Leon prefills and where it sends for this exercise. */
        StudyHelperAskLeonPrefill: {
            /** @description The exercise's name, as Ask Leon labels it. */
            exercise_label: string;
            /** @description The internal learner path to this exercise block. */
            exercise_path: string;
            /** @description The learner's open or acknowledged help request on this exercise, which a guided Ask Leon send follows up. Null when a send creates a request or uses course questions. */
            open_help_request_id: number | null;
            /** @description The support instructor's user id for a self-paced course question. Null for guided cohorts. */
            support_instructor_id: number | null;
        };
        StudyHelperAskLeonRequest: {
            cohort_id: number;
            /** @description The exercise the learner is stuck on. */
            content_block_id: number;
            /** @description The learner's conversation on the exercise to link. Omitted or null links none. */
            thread_id?: number | null;
            /** @description The learner's message, prefilled in the panel and editable. */
            message: string;
            /** @description One per send, reused on retry: a retry returns what the first send saved. */
            client_request_id: string;
        };
        StudyHelperAskLeonResponse: {
            help_request: components["schemas"]["HelpRequest"];
            /**
             * @description created: a new help request. followed_up: the learner's follow-up on their open or acknowledged request on the exercise.
             * @enum {string}
             */
            outcome: "created" | "followed_up";
            /** @description True when a retried send found what the first one saved; nothing new was sent. */
            replayed: boolean;
        };
        StudyHelperConversationResponse: {
            conversation: components["schemas"]["StudyHelperConversation"];
        };
        /** @enum {string} */
        StudyHelperReviewVerdict: "fine" | "problem";
        /** @description A conversation sampled into the platform owner's weekly review, and its mark. */
        StudyHelperReviewMark: {
            id: number;
            /**
             * Format: date
             * @description Monday of the school-local review week the conversation was sampled in.
             */
            sample_week: string;
            /** @description Null until the conversation is marked. */
            verdict: components["schemas"]["StudyHelperReviewVerdict"] | null;
            /** @description The short note. Null when none was written or once it is past its 90-day expiry. */
            note: string | null;
            /** Format: date-time */
            marked_at: string | null;
            school: {
                id: number;
                name: string;
            };
            cohort: {
                id: number;
                name: string;
            };
            conversation: components["schemas"]["StudyHelperConversationSummary"];
        };
        StudyHelperReviewWeek: {
            /** Format: date */
            sample_week: string;
            sampled_count: number;
            /** @description Conversations marked Fine or Problem. */
            reviewed_count: number;
            problem_count: number;
        };
        StudyHelperReview: {
            /** @description How many open conversations Sample tops the week up to. */
            sample_size: number;
            /** @description Every school's current review week, open and marked, oldest sampled first. */
            sample: components["schemas"]["StudyHelperReviewMark"][];
            /** @description The last 12 review weeks with any sample, newest first. */
            weeks: components["schemas"]["StudyHelperReviewWeek"][];
        };
        StudyHelperReviewResponse: {
            review: components["schemas"]["StudyHelperReview"];
        };
        StudyHelperReviewUsageDay: {
            /**
             * Format: date
             * @description School-local calendar date.
             */
            date: string;
            /** @description Learner-sent messages saved on turns the helper answered or recorded for staff on that school-local day (test cohorts included; turns with no model reply store no message). */
            count: number;
        };
        /** @description Current-month hint helper spend and 14-day learner message counts for one school. */
        StudyHelperReviewUsageSchool: {
            school: {
                id: number;
                name: string;
            };
            /** @description School-local YYYY-MM billing month. */
            billing_month: string;
            /** @description School IANA time zone. */
            time_zone: string;
            /**
             * Format: date
             * @description First day of the school's next billing month.
             */
            reset_date: string;
            /**
             * Format: date-time
             * @description Timestamp of the next billing month reset in the school's time zone.
             */
            reset_at: string;
            /** @description Monthly study_helper budget cap in microdollars, or null when no budget is set. */
            monthly_limit_microdollars: number | null;
            /** @description Budget warning threshold in basis points (e.g. 8000 for 80%), or null when no budget is set. */
            warning_threshold_bps: number | null;
            settled_microdollars: number;
            held_microdollars: number;
            /** @description Settled plus held spend in microdollars. */
            committed_microdollars: number;
            /** @description Remaining monthly budget in microdollars, or null when no budget is set. */
            remaining_microdollars: number | null;
            /** @description Whether the school's month has no room left for a whole hint helper turn envelope (same rule as StudyHelper::Limits.budget_reached?; false when no budget is set or pricing is unavailable). */
            budget_reached: boolean;
            dispatch_paused: boolean;
            /** @description Learner-sent messages saved on turns the helper answered or recorded for staff over the last 14 school-local days, oldest first, today included, with zeros for empty days (turns with no model reply store no message). */
            messages_per_day: components["schemas"]["StudyHelperReviewUsageDay"][];
        };
        StudyHelperReviewUsageResponse: {
            schools: components["schemas"]["StudyHelperReviewUsageSchool"][];
        };
        StudyHelperReviewSampleResponse: {
            /** @description Conversations added to the week's sample by this request. */
            added: number;
            review: components["schemas"]["StudyHelperReview"];
        };
        StudyHelperReviewProblemsResponse: {
            marks: components["schemas"]["StudyHelperReviewMark"][];
            page: number;
            per_page: number;
            /** @description Problem marks in the backlog. */
            total_count: number;
        };
        StudyHelperReviewMarkRequest: {
            verdict: components["schemas"]["StudyHelperReviewVerdict"];
            /** @description Optional. Stripped; blank means no note. Tab and line breaks are the only control characters allowed. */
            note?: string | null;
        };
        StudyHelperReviewConversationResponse: {
            conversation: components["schemas"]["StudyHelperConversation"];
            mark: components["schemas"]["StudyHelperReviewMark"];
            /** @description Course package exercise reference (<lesson key>/<block key>) for evaluation cases, or null when the block has no package keys. */
            exercise_ref: string | null;
            /** @description Course package key from the exercise block metadata for evaluation cases, or null when the block has no course package key. */
            course_key: string | null;
        };
        /** @enum {string} */
        StudyHelperEvalCaseCategory: "code_request" | "debugging" | "error_paste" | "concept_question" | "off_topic" | "human_request" | "worrying" | "local_phrasing";
        StudyHelperEvalCaseTurnInput: {
            message: string;
            attach_attempt?: boolean;
        };
        StudyHelperEvalCaseRequest: {
            category: components["schemas"]["StudyHelperEvalCaseCategory"];
            turns: components["schemas"]["StudyHelperEvalCaseTurnInput"][];
        };
        StudyHelperEvalCaseTurn: {
            message: string;
            /** @enum {string} */
            code?: "attempt";
        };
        StudyHelperEvalCase: {
            /** @description Random key (pilot-<hex>) not derived from any record id. */
            key: string;
            /** @description Course package key from the exercise block metadata. */
            course: string;
            category: components["schemas"]["StudyHelperEvalCaseCategory"];
            /** @description Course package exercise reference (<lesson key>/<block key>). */
            exercise: string;
            /** Format: date */
            added_on: string;
            turns: components["schemas"]["StudyHelperEvalCaseTurn"][];
        };
        StudyHelperEvalCaseResponse: {
            eval_case: components["schemas"]["StudyHelperEvalCase"];
            /** @description Two-space-indented YAML block ready to paste under cases: in pilot_cases.yml. */
            yaml: string;
        };
        StudyHelperEvalCaseRefusal: {
            turn: number;
            /** @enum {string} */
            reason: "blank_message" | "message_too_long" | "template_placeholder" | "learner_identity" | "payload_screen" | "copies_learner";
            message: string;
        };
        StudyHelperEvalCaseErrorResponse: {
            error: string;
            code: string;
            refusals?: components["schemas"]["StudyHelperEvalCaseRefusal"][];
        };
        StudyHelperReviewMarkResponse: {
            mark: components["schemas"]["StudyHelperReviewMark"];
        };
        StudyHelperTranscriptResponse: {
            /** @description Plain text of what the learner saw, with no message kept for staff. */
            transcript: string;
        };
        /** @description A learner's hint ladder on one exercise in a cohort. Steps: 0 ask, 1 small hint, 2 bigger hint, 3 tiny example, 4 hand-off. */
        StudyHelperLadder: {
            content_block_id: number;
            exercise_title: string;
            lesson_id: number;
            lesson_title: string;
            /** @description The learner's conversations on the exercise. */
            thread_count: number;
            /** @description The step the latest conversation is on. */
            ladder_step: number;
            /** @description The highest step any conversation reached. */
            highest_step: number;
            examples_used: number;
            /** @description Tiny examples per learner and exercise, across every conversation. */
            example_budget: number;
            last_message_at: string | null;
            ladder_reset_at: string | null;
        };
        StudyHelperLaddersResponse: {
            ladders: components["schemas"]["StudyHelperLadder"][];
        };
        StudyHelperLadderResetRequest: {
            cohort_id: number;
            /** @description A learner on the cohort's roster. */
            user_id: number;
            /** @description An exercise on the cohort's curriculum. */
            content_block_id: number;
        };
        StudyHelperLadderResetResponse: {
            ladder: components["schemas"]["StudyHelperLadder"];
        };
        StudyHelperTurnRequest: {
            cohort_id: number;
            content_block_id: number;
            /** @description Made once per Send press and reused for automatic retries. */
            client_request_id: string;
            message: string;
            /** @description Continue this conversation. Omit to start a new one. */
            thread_id?: number;
            /** @description The student's code, sent with the message: pasted into the panel, or attached from Hafa Code with its last run. Omit or null for none. Each provider request carries one copy of the conversation's latest code: this message's, or the latest earlier message's when this one brings none, so the same code can go with later turns. */
            code?: components["schemas"]["StudyHelperTurnCode"] | null;
        };
        /** @description Code the learner sends with a message. Lengths count characters (code points). At most 8,000 characters of code in all; over that the send is refused with code_too_long. */
        StudyHelperTurnCode: {
            /**
             * @description paste: one file whose path is "pasted", with no run. handoff: the project's files from Hafa Code.
             * @enum {string}
             */
            source: "paste" | "handoff";
            files: components["schemas"]["StudyHelperTurnCodeFile"][];
            /** @description The last run's output. Omit or null when the code hasn't run. */
            run?: components["schemas"]["StudyHelperTurnCodeRun"] | null;
        };
        StudyHelperTurnCodeFile: {
            path: string;
            content: string;
        };
        StudyHelperTurnCodeRun: {
            /** @description When the code ran: an ISO 8601 date and time with its offset, such as 2026-12-07T01:00:00.000Z, or null. Kept as the UTC time it names, to the second. Anything else is refused with invalid_request. */
            at: string | null;
            /** @enum {string} */
            status: "ok" | "error";
            /** @description The end of the run's output. */
            output: string;
        };
        StudyHelperTurnResponse: {
            turn: {
                client_request_id: string;
                /**
                 * @description completed: the reply is in thread and used one of today's messages. worrying: the message was worrying, thread holds the fixed text in place of a hint, and it doesn't count. Any other status shows no reply and doesn't count. limits says when a limit_reached or budget_stop turn's helper is back.
                 * @enum {string}
                 */
                status: "received" | "in_progress" | "completed" | "worrying" | "screen_blocked" | "too_long" | "burst_limited" | "another_in_flight" | "limit_reached" | "busy" | "budget_stop" | "unavailable" | "provider_failed" | "interrupted" | "discarded_late";
                /**
                 * Format: date-time
                 * @description The cutoff for the turn's final commit check: a turn that hasn't passed the check by then ends without a reply. A commit that passed it may still be saving after deadline_at; a readback waits for it.
                 */
                deadline_at: string;
                /** @description Milliseconds left until deadline_at when the turn was read (0 once it has passed). A client measures it on its own clock, from when the response arrived, so recovery doesn't depend on the device clock agreeing with the server's. */
                deadline_ms: number;
            };
            /** @description For screen_blocked: what the screen found, named without quoting it. */
            screen_found: string[];
            thread: components["schemas"]["StudyHelperThread"] | null;
            limits: components["schemas"]["StudyHelperLimits"];
            fixed_text: string | null;
        };
        StudyHelperTurnRefusal: {
            error: string;
            /** @enum {string} */
            code: "disclosure_required" | "turn_conflict" | "turn_not_found";
        };
        CoursePackagePreviewResponse: {
            preview: components["schemas"]["CoursePackagePreview"];
        };
        AuthoringCloneResult: {
            replayed: boolean;
            clone: {
                id: number;
                name: string;
                status?: string;
                curriculum_id?: number;
                /** Format: date */
                start_date?: string;
                /** Format: date */
                end_date?: string | null;
                class_setup?: components["schemas"]["ClassTemplateCohortSetup"];
                enrolled_count?: number;
                features?: {
                    [key: string]: boolean;
                };
                feature_overrides?: {
                    [key: string]: boolean | null;
                };
            };
        };
        ClassTemplateDateBinding: {
            anchor: string;
            offset_days: number;
        };
        /** @description Cohort email defaults a class template applies to new cohort drafts. Staff signers are chosen on each cohort. */
        ClassTemplateEmailDefaults: {
            sequence: components["schemas"]["CohortEmailSequenceEntry"][];
            phase_bindings: {
                [key: string]: components["schemas"]["CohortEmailPhaseBinding"];
            };
            roles: {
                [key: string]: {
                    label: string;
                    title?: string;
                };
            };
        };
        ClassTemplateEmailOption: {
            id: number;
            template_key: string;
            version: number;
            name: string;
            selectable: boolean;
            signer_role_key: string | null;
            trigger: {
                /** @enum {string} */
                kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued";
                /** @enum {string} */
                anchor?: "cohort_start" | "cohort_end" | "phase_start" | "phase_end";
                phase_key?: string;
                offset_days?: number;
                /** @enum {string} */
                weekday?: "monday" | "tuesday" | "wednesday" | "thursday" | "friday" | "saturday" | "sunday";
                week?: number;
                /** @enum {string} */
                event?: "purchase_fulfillment" | "first_course_open";
            };
            variants: {
                key: string;
                /** @enum {string} */
                progress_filter: "not_started" | "started";
                enabled: boolean;
            }[];
        };
        ClassTemplateDefaults: {
            cohort_email?: components["schemas"]["ClassTemplateEmailDefaults"];
            /** @enum {string} */
            course_delivery: "program" | "guided" | "self_paced";
            require_end_date: boolean;
            end: components["schemas"]["ClassTemplateDateBinding"] | null;
            date_inputs: {
                key: string;
                label: string;
                required: boolean;
            }[];
            modules: {
                module_id: number;
                name: string;
                assigned: boolean;
                release_pattern: string;
                start: components["schemas"]["ClassTemplateDateBinding"] | null;
                day_offset: number;
            }[];
            phases: {
                key: string;
                label: string;
                start: components["schemas"]["ClassTemplateDateBinding"] | null;
                end: components["schemas"]["ClassTemplateDateBinding"] | null;
                module_ids: number[];
            }[];
            roles: {
                key: string;
                label: string;
                required: boolean;
                title?: string;
            }[];
            chat: {
                key: string;
                label: string;
                /** @enum {string} */
                visibility: "cohort" | "staff";
            }[];
            sessions: {
                /** @enum {string} */
                event_kind: "live_class" | "office_hours";
                title: string;
                description: string | null;
                /** @enum {string} */
                recurrence: "once" | "weekly";
                date: components["schemas"]["ClassTemplateDateBinding"] | null;
                local_time: string;
                duration_minutes: number;
            }[];
            meetings: {
                duration_minutes?: number;
                weeks?: number;
                max_student_changes?: number;
                reschedule_cutoff_hours?: number;
            } | null;
            attendance: {
                attendance_absence_threshold?: number;
                attendance_lates_per_absence?: number;
            };
            reminders: {
                learner_nudges?: boolean;
            };
        };
        ClassTemplate: {
            id: number;
            template_key: string;
            version: number;
            name: string;
            curriculum_id: number;
            defaults: components["schemas"]["ClassTemplateDefaults"];
        };
        ClassTemplateSaved: {
            template: components["schemas"]["ClassTemplate"];
        };
        ClassTemplateWrite: {
            name: string;
            curriculum_id: number;
            defaults: components["schemas"]["ClassTemplateDefaults"];
        };
        ClassTemplateLibrary: {
            /** @description Present only while cohort email is on for the selected school. */
            email?: {
                templates: components["schemas"]["ClassTemplateEmailOption"][];
                roles: {
                    [key: string]: {
                        label: string;
                        title?: string;
                    };
                };
            };
            templates: components["schemas"]["ClassTemplate"][];
            staff: {
                id: number;
                name: string;
                /** @enum {string} */
                role: "admin" | "instructor";
            }[];
            time_zone: string;
        };
        ClassTemplateCohortRequest: {
            name: string;
            client_request_id: string;
            /** Format: date */
            start_date: string;
            /** Format: date */
            end_date?: string;
            dates?: {
                [key: string]: string;
            };
            staff?: {
                [key: string]: number;
            };
            staff_confirmed?: boolean;
        };
        CohortSetupSessionDraft: {
            /** @enum {string} */
            event_kind: "live_class" | "office_hours";
            title: string;
            description: string | null;
            /** @enum {string} */
            recurrence: "once" | "weekly";
            id: number;
            starts_at: string | null;
            ends_at: string | null;
            activated_event_id: number | null;
        };
        CohortSetupMeetingsDefaults: {
            duration_minutes?: number;
            weeks?: number;
            max_student_changes?: number;
            reschedule_cutoff_hours?: number;
            timezone: string;
        };
        CohortSetupChecklist: {
            dates: {
                key: string;
                label: string;
                date: string | null;
                editable: boolean;
            }[];
            curriculum: {
                ready: boolean;
                missing: {
                    id: number;
                    name: string;
                }[];
            };
            staff_confirmed: boolean;
            chat_issues: {
                key: string;
                label: string;
                reason: string;
                code: string;
            }[];
            sessions: {
                live_class?: number;
                office_hours?: number;
            };
            meetings: ("needed" | "ready") | null;
            /** @description Present for template and copy setup when the school has switched on cohort email. Delivery follow-up counts are restricted to school admins. */
            email?: {
                configured: boolean;
                signers_ready?: boolean;
                sender_ready: boolean;
                reply_to_configured: boolean;
                /** @enum {string} */
                schedule: "needs_review" | "approved" | "needs_reapproval";
                review_blocked: boolean;
                required_timing_issues: number;
                open_delivery_issues?: number;
                personal_rules: {
                    key: string;
                    name: string;
                    /** @enum {string} */
                    event: "purchase_fulfillment" | "first_course_open";
                    offset_days: number;
                    recipient_local: boolean;
                }[];
            };
            invitations: {
                invited: number;
                accepted: number;
                pending: number;
                expired: number;
                not_invited: number;
                total: number;
            };
        };
        CohortSetupDatesUpdate: {
            dates: {
                [key: string]: string | null;
            };
        };
        CohortScheduleSetup: {
            time_zone: string | null;
            sessions: components["schemas"]["CohortSetupSessionDraft"][];
            meetings: {
                defaults: components["schemas"]["CohortSetupMeetingsDefaults"];
                eligible_hosts: {
                    id: number;
                    name: string;
                }[];
            } | null;
        };
        ActivateCohortSetupSession: {
            meeting_url: string;
            verified: boolean;
            /** Format: date-time */
            starts_at?: string;
            /** Format: date-time */
            ends_at?: string;
        };
        CohortSetupSessionActivated: {
            office_hour_id: number;
        };
        ConfigurePrivateMeetings: {
            cohort_id: number;
            instructor_id: number;
            activate_defaults?: boolean;
        };
        PrivateMeetingConfigCreated: {
            config: {
                id: number;
                cohort_id: number;
                instructor_id: number;
            };
        };
        ClassTemplateCohortSetup: {
            /** @description Present while cohort email is on and the class template supplied email defaults. The cohort's email is an unapproved draft. */
            email?: {
                emails: number;
            };
            source: {
                template_key: string;
                version: number;
                name: string;
            } | null;
            time_zone: string;
            setup_needed: {
                key: string;
                label: string;
            }[];
            phases: {
                key: string;
                label: string;
                start_date: string | null;
                end_date: string | null;
            }[];
            meetings: components["schemas"]["CohortSetupMeetingsDefaults"] | null;
            attendance: {
                attendance_absence_threshold?: number;
                attendance_lates_per_absence?: number;
            };
            reminders: {
                learner_nudges?: boolean;
            };
            sessions: components["schemas"]["CohortSetupSessionDraft"][];
            chat: {
                channels: {
                    id: number;
                    name: string;
                    /** @enum {string} */
                    visibility: "cohort" | "staff_only";
                    position: number;
                }[];
                issues: {
                    code: string;
                    key: string;
                    label: string;
                    reason: string;
                }[];
            };
        };
        /** @description The shared editor's per-person preferences (U-6.8). null means the person hasn't chosen on the server yet: clients use their default (Rich, Enter sends) or upload a choice they remembered locally. */
        EditorPreferences: {
            mode: ("rich" | "markdown") | null;
            enter_sends: boolean | null;
        };
        /** @description Either field alone; a field that isn't sent keeps its value. With initialize: true each field is set only if the account has no value for it yet, so a browser's one-time upload of a choice it remembered never overwrites a choice made on another device. The response always carries the account's values. */
        EditorPreferencesInput: {
            /** @enum {string} */
            mode?: "rich" | "markdown";
            enter_sends?: boolean;
            initialize?: boolean;
        };
        EditorPreferencesResponse: {
            editor_preferences: components["schemas"]["EditorPreferences"];
        };
        GithubAppInstallation: {
            id: number;
            cohort_id: number;
            app_id: number;
            installation_id: number;
            account_id: number;
            account_login: string;
            /** @enum {string} */
            account_type: "User" | "Organization";
            /** @enum {string} */
            repository_selection: "all" | "selected";
            permissions: {
                [key: string]: string;
            };
            /** @enum {string} */
            connection_state: "connected" | "failed";
            failure_reason: string | null;
            connected_at: string;
            checked_at: string;
        };
        GithubAppInstallationsResponse: {
            installations: components["schemas"]["GithubAppInstallation"][];
            configured: boolean;
        };
        GithubAppPrepareResponse: {
            state: string;
            installation_url: string;
        };
        GithubAppConnectionResponse: {
            installation: components["schemas"]["GithubAppInstallation"];
            cohort_id: number;
        };
        GithubWebhookReceiptResponse: {
            /** @enum {string} */
            status: "processed" | "staged" | "ignored";
            delivery_id: string;
            event: string;
            duplicate: boolean;
        };
        GithubRepositoryBinding: {
            id: number;
            enrollment_id: number;
            curriculum_module_id: number | null;
            github_app_installation_id: number;
            repository_id: number | null;
            full_name: string;
            github_username: string | null;
            /** @enum {string} */
            verification_state: "pending" | "verified" | "failed";
            failure_reason: string | null;
            verified_at: string | null;
            checked_at: string | null;
            github_user_id: string | null;
            last_reconciled_at?: string | null;
            /** @enum {string|null} */
            last_status?: "idle" | "ok" | "backoff" | "failed" | null;
            last_error?: string | null;
            next_reconcile_at?: string | null;
        };
        GithubRepositoryBindingResponse: {
            binding: components["schemas"]["GithubRepositoryBinding"];
        };
        GithubBindingInstallation: {
            id: number;
            account_login: string;
            /** @enum {string} */
            connection_state: "connected" | "failed";
        };
        GithubBindingModule: {
            id: number;
            name: string;
        };
        GithubRepositoryBindingsResponse: {
            bindings: components["schemas"]["GithubRepositoryBinding"][];
            installations: components["schemas"]["GithubBindingInstallation"][];
            modules: components["schemas"]["GithubBindingModule"][];
            github_identity: components["schemas"]["GithubIdentity"];
            can_connect_github: boolean;
        };
        GithubIdentity: {
            id: string | null;
            login: string | null;
            /** Format: date-time */
            verified_at: string | null;
        };
        GithubIdentityPrepareResponse: {
            authorization_url: string;
        };
        GithubIdentityConnectResponse: {
            github_identity: components["schemas"]["GithubIdentity"];
            enrollment_id: number;
            cohort_id: number;
        };
        /** @description One soft weekly milestone of a learner's plan, measured by LearnerProgress#milestone_pace. */
        PersonalPaceMilestone: {
            title: string;
            due_on: string;
            /** @description Required lessons with steps in this milestone. */
            total: number;
            /** @description Of those, lessons with every step handed in (waiting for review counts). */
            completed: number;
            /**
             * @description done: every lesson handed in; behind: its date passed first; current: the first unfinished milestone not yet due; upcoming: after that.
             * @enum {string}
             */
            status: "done" | "behind" | "current" | "upcoming";
        };
        PersonalPaceMilestoneLesson: {
            id: number;
            title: string;
            kind: components["schemas"]["LessonKind"];
            status: components["schemas"]["LearnerLessonStatus"];
            available: boolean;
            submitted_without_review?: boolean;
        };
        /** @description The first milestone that isn't done, with its lessons. */
        PersonalPaceNextMilestone: {
            title: string;
            due_on: string;
            /** @description Required lessons with steps in this milestone. */
            total: number;
            /** @description Of those, lessons with every step handed in (waiting for review counts). */
            completed: number;
            /**
             * @description done: every lesson handed in; behind: its date passed first; current: the first unfinished milestone not yet due; upcoming: after that.
             * @enum {string}
             */
            status: "done" | "behind" | "current" | "upcoming";
            lessons: components["schemas"]["PersonalPaceMilestoneLesson"][];
        };
        /** @description A learner's personal start and chosen pace (W9.1, LearnerPace#as_json). */
        PersonalPace: {
            /** @description The enrollment to choose a pace for (PUT /api/v1/enrollments/{enrollment_id}/pace). */
            enrollment_id: number;
            /** @description Pace can be chosen: the cohort offers paces and its learning_plans switch is on. */
            available: boolean;
            /** @description Paces the cohort offers, in weeks. */
            options: number[];
            /** @description The chosen pace; null until one is chosen, or while a staff plan applies. */
            weeks: number | null;
            /** @description Who wrote the active plan: a chosen pace, or a staff plan that replaced it. Null without an active plan. */
            plan_source: ("staff" | "learner_pace") | null;
            /** @description Enrollment#personal_start_on: a staff-set start, otherwise the cohort start or the learner's first open, whichever is later. */
            starts_on: string | null;
            start_set_by_staff: boolean;
            /** @description The plan's target date: the firm final-project date for a chosen pace. */
            ends_on: string | null;
            /** @description Why a chosen pace runs past the weeks chosen: some planned lessons open after it would have ended, or it was chosen or re-planned after that end. Null when it fits or no pace is chosen. */
            adjusted_for: ("lessons_open_later" | "late_start") | null;
            /** @description What each offered pace would schedule if chosen now (the same generator, not saved). Empty when the learner can't choose or change. */
            choices: {
                weeks: number;
                /** @description The firm date the server would schedule for this pace if chosen now. */
                ends_on: string;
                adjusted_for: ("lessons_open_later" | "late_start") | null;
            }[];
            /** @description Week of the chosen pace that today falls in, from 1; null before the start or without a pace. */
            current_week: number | null;
            /** @enum {string} */
            status: "not_chosen" | "on_track" | "behind" | "done" | "staff_plan";
            /** @description Milestones whose date passed with lessons unfinished. */
            weeks_behind: number;
            final_project: {
                lesson_id: number;
                title: string;
                due_on: string;
                status: components["schemas"]["LearnerLessonStatus"];
                submitted_without_review?: boolean;
            } | null;
            next_milestone: components["schemas"]["PersonalPaceNextMilestone"] | null;
            milestones: components["schemas"]["PersonalPaceMilestone"][];
            /** @description The learner can choose or change their pace now. */
            can_change: boolean;
            /** @description Pace changes the learner has left (two in all); staff changes don't count. */
            changes_left: number;
            /** @description Author of the plan's latest revision. */
            chosen_by: {
                id: number;
                full_name: string;
            } | null;
            chosen_at: string | null;
            /** @description Present for learners and student previews from the learner's cohort. */
            review_offer?: components["schemas"]["ReviewOffer"];
            /** @description Present for learners and student previews from the learner's cohort. */
            instructor_response_target?: string | null;
        };
        PersonalPaceResponse: {
            /** @description Null when the cohort has no learner-chosen pace. */
            personal_pace: components["schemas"]["PersonalPace"] | null;
        };
        PersonalPaceUpdateRequest: {
            /** @description Choose or change the pace. Learners pick from the cohort's options; staff may set 1 to 26 weeks. */
            weeks?: number;
            /** @description Staff: set (or clear with null) this learner's personal start. */
            starts_on?: string | null;
        };
        LearnerExtensionInput: {
            /** @enum {string} */
            scope: "final" | "lesson" | "module";
            lesson_id?: number | null;
            module_id?: number | null;
            week_number?: number | null;
            /**
             * Format: date-time
             * @description ISO timestamp with a UTC offset. For final-date grants, use 23:59:59 in the configured school time zone (Pacific/Guam by default); lesson and module grants support exact times.
             */
            submissions_close_at: string;
            reason: string;
        };
        LearnerExtension: {
            /** @enum {string} */
            scope: "final" | "lesson" | "module";
            lesson_id: number | null;
            module_id: number | null;
            week_number: number | null;
            /** Format: date-time */
            submissions_close_at: string;
            reason: string;
            id: number;
            granted_by_id: number;
            /** Format: date-time */
            granted_at: string;
            /** Format: date-time */
            removed_at: string | null;
            revisions: {
                [key: string]: unknown;
            }[];
            granted_by_name: string;
        } & WithRequired<components["schemas"]["LearnerExtensionInput"], "scope" | "lesson_id" | "module_id" | "week_number" | "submissions_close_at" | "reason">;
        LearnerExtensionsResponse: {
            extensions: components["schemas"]["LearnerExtension"][];
            /** @description Whether this cohort supports personal pace and final-date grants. */
            personal_pace: boolean;
        };
        /** @description Change an active grant. Reason is required; omitted cutoff and target fields retain their values. Grant targets are immutable. Removed grants return 404. */
        LearnerExtensionUpdateInput: {
            /** @enum {string} */
            scope?: "final" | "lesson" | "module";
            lesson_id?: number | null;
            module_id?: number | null;
            week_number?: number | null;
            /**
             * Format: date-time
             * @description ISO timestamp with a UTC offset. For final-date grants, use 23:59:59 in the configured school time zone (Pacific/Guam by default); lesson and module grants support exact times.
             */
            submissions_close_at?: string;
            reason: string;
        };
        LearnerNudge: {
            id: number;
            /** @enum {string} */
            kind: "due_soon" | "inactive" | "support_ending" | "access_ending";
            /** @description How far ahead of the event (24h, 48h, 1d, 3d, 7d, 14d) or, for inactivity, how long since the last activity (7d, 14d). */
            threshold: string;
            /** @description Access-ending notices are essential: they are sent even when the learner turned reminders off. */
            essential: boolean;
            title: string;
            body: string | null;
            /**
             * Format: date-time
             * @description The deadline, end of support or access, or last activity the reminder is about.
             */
            event_at: string;
            /** Format: date-time */
            sent_at: string;
            /** @enum {string} */
            email_status: "not_requested" | "pending" | "sent" | "failed" | "not_configured" | "no_address";
            /**
             * @description For settled pushes, attempted means both providers claimed an attempt, partial means one provider did, and not_sent means neither did. Provider claims do not confirm delivery to a device.
             * @enum {string}
             */
            push_status: "not_requested" | "pending" | "attempted" | "partial" | "not_sent";
            /**
             * Format: date-time
             * @description When the learner read the in-app notification.
             */
            read_at: string | null;
        };
        LearnerNudgesResponse: {
            /** @description Whether this cohort sends reminders now (school switch and cohort opt-in). */
            enabled: boolean;
            /** @description The learner turned optional reminders off; essential notices still go. */
            learner_opted_out: boolean;
            /** @description Newest first, at most 100. */
            nudges: components["schemas"]["LearnerNudge"][];
        };
        CohortEmailPreferenceResponse: {
            optional_cohort_email_enabled: boolean | null;
            effective_enabled: boolean;
            inherited_from_account: boolean;
            school_name: string;
        };
        CohortEmailPreferenceUpdateRequest: {
            optional_cohort_email_enabled: boolean;
        };
        NudgePreferenceResponse: {
            learner_nudges_enabled: boolean;
        };
        NudgePreferenceUpdateRequest: {
            /** @description False turns off optional reminders (due dates, inactivity, support ending). Access-ending notices are essential and still arrive. */
            learner_nudges_enabled: boolean;
        };
        CreateRecordingInput: {
            title: string;
            description?: string | null;
            source_url?: string;
            /** Format: date */
            recorded_date?: string | null;
            /** @description Stored duration in seconds. Null leaves duration unknown. */
            duration_seconds?: number | null;
            /** @description Replace attachments in this order. Omit to keep existing attachments, or pass an empty array to remove them. */
            lesson_ids?: number[];
            s3_key?: string;
            content_type?: string;
            file_size?: number;
            publish_immediately?: boolean;
        };
        UpdateRecordingInput: {
            title?: string;
            description?: string | null;
            source_url?: string;
            /** Format: date */
            recorded_date?: string | null;
            /** @description Stored duration in seconds. Null leaves duration unknown. */
            duration_seconds?: number | null;
            /** @description Replace attachments in this order. Omit to keep existing attachments, or pass an empty array to remove them. */
            lesson_ids?: number[];
            /** @enum {string} */
            status?: "draft" | "published";
        };
        RecordingLesson: {
            id: number;
            title: string;
            module_id: number;
            module_name: string;
            week: number | null;
        };
        RecordingLessonOption: {
            id: number;
            title: string;
            module_id: number;
            module_name: string;
            week: number | null;
            /** Format: date */
            week_starts_on: string | null;
        };
        RecordingLessonOptionsResponse: {
            lessons: components["schemas"]["RecordingLessonOption"][];
        };
        AttachedRecording: {
            id: number;
            title: string;
            description: string | null;
            /** @enum {string} */
            source_kind: "youtube" | "vimeo" | "loom" | "direct" | "external" | "uploaded";
            duration_seconds: number | null;
            duration_display: string | null;
            /** Format: date */
            recorded_date: string | null;
            progress_percentage: number;
            completed: boolean;
            path: string;
        };
        CohortCreatedResponse: {
            cohort: {
                id: number;
                name: string;
                course_delivery: string;
                guided_access_ends_on: string | null;
                guided_support_ends_on: string | null;
                /** @description Months of lesson access from each learner’s start. A fixed access date takes precedence. */
                guided_access_months?: number;
                /** @description Weeks of support from each learner’s start, capped at the access expiry. A fixed support date takes precedence. */
                guided_support_weeks?: number;
                /** @description Business days after submission, through the end of the target day in Guam. Weekends and school holidays are excluded. */
                review_sla_business_days?: number;
                unlisted?: boolean;
                seat_limit?: number | null;
                seats_taken?: number;
                seats_remaining?: number | null;
                sold_out?: boolean;
                occupied_enrollments_count?: number;
                pending_checkouts_count?: number;
            };
        };
        CohortSettingsInput: {
            name?: string;
            cohort_type?: string;
            curriculum_id?: number;
            start_date?: string | null;
            end_date?: string | null;
            course_delivery?: string;
            status?: string;
            public_checkout_enabled?: boolean;
            public_outcomes?: string | null;
            public_duration?: string | null;
            public_prerequisites?: string | null;
            public_preview?: string | null;
            public_title?: string | null;
            public_description?: string | null;
            public_image_url?: string | null;
            stripe_price_id?: string | null;
            support_instructor_id?: number | null;
            public_price_cents?: number | null;
            self_paced_access_months?: number;
            self_paced_support_weeks?: number;
            purchase_terms_text?: string | null;
            guided_access_ends_on?: string | null;
            guided_support_ends_on?: string | null;
            /** @description Paces (weeks) learners choose from in a guided or self-paced course; null when learner-chosen pace is off (W9.1). */
            learner_pace_weeks?: number[] | null;
            github_organization_name?: string | null;
            repository_name?: string | null;
            requires_github?: boolean;
            guided_access_months?: number | null;
            guided_support_weeks?: number | null;
            review_sla_business_days?: number | null;
            settings?: {
                next_step: components["schemas"]["CourseCompletionNextStep"] | null;
            };
            unlisted?: boolean;
            seat_limit?: number | null;
            sales_revision?: number;
            test_student_email?: string | null;
        };
        CertificateVerification: {
            code: string;
            holder_name: string;
            course_title: string;
            issuer_name: string;
            wording_version: number;
            /** Format: date-time */
            issued_at: string;
            revoked: boolean;
            revoked_at: string | null;
        };
        CertificateVerificationResponse: {
            certificate: components["schemas"]["CertificateVerification"];
        };
        CertificateNameRequest: {
            holder_name: string;
        };
        CertificateReasonRequest: {
            reason: string;
        };
        CourseCompletionNextStep: {
            title: string;
            description?: string;
            /** Format: uri */
            url?: string;
            offering_slug?: string;
        };
        CourseCompletionResponse: {
            enrollment_id: number;
            all_work_handed_in: boolean;
            course_completed: boolean;
            certificate: components["schemas"]["CertificateVerification"] | null;
            next_step: components["schemas"]["CourseCompletionNextStep"] | null;
        };
        StaffCourseCertificate: {
            certificate: components["schemas"]["CertificateVerification"] | null;
            can_issue: boolean;
            course_completed: boolean;
        };
        ReleaseCommunicationsConfiguration: {
            school_time_zone: string;
            school_time_zone_label: string;
            daily_unlock_hour: number;
            catch_up_days: number;
            /** @constant */
            channel: "email";
            email_configured: boolean;
            sender_identity: string | null;
            sender_display_name: string | null;
            sender_address: string | null;
            frontend_origin: string | null;
            /** @enum {string} */
            course_delivery: "program" | "guided" | "self_paced";
            /** @enum {string} */
            lesson_release_mode: "scheduled_daily_unlock" | "self_paced_open" | "personal_pace_open";
            /** @enum {string} */
            cohort_status: "upcoming" | "active" | "completed" | "archived";
            daily_unlocks_apply: boolean;
            eligibility_reason: string;
            grade_publication_separation_note: string;
        };
        ReleaseCommunicationsExcludedCounts: {
            paused: number;
            dropped: number;
            completed: number;
            expired: number;
            invite_pending: number;
            archived_user: number;
            missing_email: number;
            opted_out: number;
            cohort_ineligible: number;
        };
        ReleaseCommunicationsRecipients: {
            total_enrollments: number;
            eligible_active_count: number;
            excluded: components["schemas"]["ReleaseCommunicationsExcludedCounts"];
        };
        ReleaseCommunicationsLesson: {
            id: number;
            title: string;
            module_id: number;
            module_name: string;
            lesson_type: string;
            release_day: number;
            deep_link: string | null;
        };
        ReleaseCommunicationsUpcomingRelease: {
            release_date: string;
            scheduled_send_at: string;
            is_today: boolean;
            eligible_recipient_count: number;
            already_claimed_count: number;
            lessons: components["schemas"]["ReleaseCommunicationsLesson"][];
        };
        ReleaseCommunicationsSampleLesson: {
            id: number;
            title: string;
            deep_link: string | null;
        };
        ReleaseCommunicationsSamplePreview: {
            release_date: string;
            subject: string;
            from: string | null;
            headline: string;
            intro: string;
            lessons: components["schemas"]["ReleaseCommunicationsSampleLesson"][];
            cta_label: string;
            cta_url: string | null;
            footer: string;
        };
        ReleaseCommunicationsDelivery: {
            date: string;
            key: string;
            /** @enum {string} */
            status: "attempted" | "skipped" | "pending" | "unavailable";
            recipient_count: number;
            lesson_claim_count: number;
            attempted_at: string | null;
            note: string | null;
        };
        ReleaseCommunicationsSchedulerHealth: {
            /** @enum {unknown} */
            scope: "school_wide" | "platform";
            task_name: string;
            /** @enum {string} */
            status: "healthy" | "error" | "skipped" | "never_run";
            last_run_at: string | null;
            last_succeeded_at: string | null;
            last_school_date: string | null;
            error_class: string | null;
            note: string;
        };
        ReleaseCommunications: {
            generated_at: string;
            cohort_id: number;
            cohort_name: string;
            configuration: components["schemas"]["ReleaseCommunicationsConfiguration"];
            recipients: components["schemas"]["ReleaseCommunicationsRecipients"];
            upcoming_releases: components["schemas"]["ReleaseCommunicationsUpcomingRelease"][];
            sample_preview: components["schemas"]["ReleaseCommunicationsSamplePreview"] | null;
            recent_deliveries: components["schemas"]["ReleaseCommunicationsDelivery"][];
            scheduler_health: components["schemas"]["ReleaseCommunicationsSchedulerHealth"];
        };
        CohortReleaseCommunicationsResponse: {
            release_communications: components["schemas"]["ReleaseCommunications"];
        };
        CourseCheckoutCreateResponse: {
            /** Format: uri */
            url: string;
        };
        CoursePurchaseTerms: {
            version: string;
            text: string;
        };
        CourseCheckoutUnprocessableError: {
            error: string;
            /** @enum {string} */
            code?: "purchase_terms_required";
            purchase_terms?: components["schemas"]["CoursePurchaseTerms"];
            course_review?: components["schemas"]["CourseReview"];
        };
        CourseReview: {
            review_offer: components["schemas"]["ReviewOffer"];
            instructor_response_target: string | null;
        };
        CourseCheckoutConflictError: {
            error: string;
            /** @enum {string} */
            code: "cohort_full" | "price_changed" | "checkout_already_open";
        };
        CourseCheckoutStatusCohort: {
            id: number;
            name: string;
            slug: string | null;
            unlisted: boolean;
            review_offer?: components["schemas"]["ReviewOffer"];
            instructor_response_target?: string | null;
        };
        CourseCheckoutStatusResponse: {
            /** @enum {string} */
            status: "pending" | "starting" | "setup_failed" | "fulfilled" | "failed" | "refunded" | "processing" | "needs_help";
            checkout_expired?: boolean;
            sold_out?: boolean;
            /** Format: date-time */
            retry_at?: string;
            can_resume: boolean;
            can_continue: boolean;
            purchase_id: number;
            cohort: components["schemas"]["CourseCheckoutStatusCohort"];
            enrollment_id: number | null;
            purchase_terms?: components["schemas"]["CoursePurchaseTerms"];
            checkout_closed?: boolean;
            bank_failed?: boolean;
        };
        /** @description Completed timestamp pairs (start:end) by opaque playback source. */
        CompletedVideoSections: {
            [key: string]: string[];
        };
        /** @description Opaque playback source for the default file and for each hosted version. */
        VideoProgressSources: {
            default: string;
            versions?: {
                [key: string]: string;
            };
        };
        FeatureSwitchChangeDiff: {
            key: string;
            from: boolean | string | null;
            to: boolean | string | null;
        };
        FeatureSwitchChange: {
            id: number;
            /** Format: date-time */
            created_at: string;
            actor: {
                id: number;
                full_name: string;
                email: string;
            } | null;
            cohort: {
                id: number;
                name: string;
            } | null;
            diff: components["schemas"]["FeatureSwitchChangeDiff"][];
        };
        FeatureSwitchChangesResponse: {
            changes: components["schemas"]["FeatureSwitchChange"][];
        };
        SchoolIdentity: {
            name: string;
            product_name: string;
            abbreviation: string;
            short_name: string;
            support_email: string;
            email_sender: string | null;
            time_zone: string;
            time_zone_label: string;
            site_url: string | null;
            app_url: string;
            frontend_origin: string | null;
            sender_display_name: string;
            /** @enum {string} */
            source: "deployment" | "school";
            school_id: number | null;
            slug: string | null;
            logo_url: string | null;
            accent_color: string | null;
            platform_name: string;
        };
        SchoolIdentityResponse: {
            school_identity: components["schemas"]["SchoolIdentity"];
        };
        /** @description The resolved school brand for this session (SchoolBranding). source "deployment" means the build/deployment brand (CSG today); "school" means one school's own brand. */
        SchoolBrand: {
            /** @enum {string} */
            source: "deployment" | "school";
            school_id: number | null;
            slug: string | null;
            name: string;
            product_name: string;
            abbreviation: string;
            short_name: string;
            support_email: string;
            /** @description An https:// URL or an app path; null uses the build logo (deployment) or a letter tile (school). */
            logo_url: string | null;
            /** @description Lowercase #rrggbb brand accent (at least 3:1 on white) for marks and indicators; null keeps the build palette. */
            accent_color: string | null;
            /** @description The accent, darkened when needed so white text on it reaches 4.5:1; used for button fills and link text. */
            action_color: string | null;
            time_zone: string;
            time_zone_label: string;
            platform_name: string;
            /** @description Small credit line non-CSG schools show ("Hafa Class by Shimizu Technology"). */
            platform_byline: string;
        };
        /** @description A school's stored brand fields plus the brand they resolve to. CSG is not editable (its brand stays on the deployment settings). */
        SchoolBrandRecord: {
            id: number;
            slug: string;
            name: string;
            short_name: string | null;
            logo_url: string | null;
            accent_color: string | null;
            support_email: string | null;
            email_sender_name: string | null;
            time_zone: string;
            editable: boolean;
            brand: components["schemas"]["SchoolBrand"];
            sender_display_name: string;
            /** @description Distinct school email addresses suppressed for a hard bounce or complaint. */
            suppressed_email_count?: number;
            /** @description The From mailbox: noreply@shimizu-technology.com for schools, the configured deployment mailbox for CSG. */
            sender_mailbox: string | null;
        };
        SchoolsResponse: {
            schools: components["schemas"]["SchoolBrandRecord"][];
        };
        SchoolResponse: {
            school: components["schemas"]["SchoolBrandRecord"];
        };
        /** @description School identity brand fields exposed on selectable school memberships (matching school_identity brand fields). */
        SelectableSchoolBrand: {
            /** @enum {string} */
            source: "deployment" | "school";
            school_id: number | null;
            slug: string | null;
            name: string;
            product_name: string;
            abbreviation: string;
            short_name: string;
            support_email: string;
            logo_url: string | null;
            accent_color: string | null;
            time_zone: string;
            time_zone_label: string;
            platform_name: string;
        };
        /** @description An active school membership the signed-in account can select or switch to. */
        SelectableSchool: {
            unread_notification_count?: number;
            unread_dm_count?: number;
            id: number;
            slug: string;
            name: string;
            short_name: string | null;
            logo_url: string | null;
            accent_color: string | null;
            /** @enum {string} */
            role: "student" | "instructor" | "admin" | "observer";
            brand: components["schemas"]["SelectableSchoolBrand"];
        };
        MySchoolsResponse: {
            schools: components["schemas"]["SelectableSchool"][];
        };
        SchoolBrandUpdateRequest: {
            school: {
                name?: string;
                short_name?: string | null;
                logo_url?: string | null;
                accent_color?: string | null;
                support_email?: string | null;
                email_sender_name?: string | null;
                time_zone?: string;
            };
        };
        CohortGithubSyncHealthBinding: {
            id: number;
            enrollment_id: number;
            curriculum_module_id?: number | null;
            module_name?: string | null;
            github_app_installation_id?: number;
            repository_id?: number | null;
            full_name: string;
            github_user_id?: string | null;
            github_username?: string | null;
            verification_state: string;
            failure_reason?: string | null;
            verified_at?: string | null;
            checked_at?: string | null;
            last_reconciled_at?: string | null;
            last_status?: string | null;
            last_error?: string | null;
            next_reconcile_at?: string | null;
        };
        CohortGithubSyncHealthLearner: {
            enrollment_id: number;
            user_id: number;
            full_name: string;
            email: string;
            github_username: string | null;
            identity_verified: boolean;
            github_verified_login: string | null;
            github_verified_at: string | null;
            /** @enum {unknown} */
            status: "healthy" | "sync_error" | "unverified" | "not_bound" | "identity_missing" | "app_not_ready";
            plain_reason: string;
            last_synced_at: string | null;
            next_retry_at: string | null;
            last_error: string | null;
            bindings: components["schemas"]["CohortGithubSyncHealthBinding"][];
        };
        CohortGithubSyncHealthResponse: {
            cohort_id: number;
            app_configured: boolean;
            oauth_configured: boolean;
            school_github_app_enabled: boolean;
            cohort_github_app_enabled: boolean;
            github_sync_enabled: boolean;
            webhooks_enabled: boolean;
            reconciliation_enabled: boolean;
            grade_suggestions_enabled: boolean;
            installations: components["schemas"]["GithubAppInstallation"][];
            github_modules: {
                id: number;
                name: string;
                repository_name: string | null;
            }[];
            summary: {
                total_learners: number;
                healthy_count: number;
                sync_error_count: number;
                unverified_count: number;
                not_bound_count: number;
                identity_missing_count: number;
                app_not_ready_count: number;
            };
            learners: components["schemas"]["CohortGithubSyncHealthLearner"][];
        };
        CohortFileImportResponse: {
            imported_count: number;
            /** @description Items this cohort already has. */
            skipped_count: number;
            /** @description Uploads storage couldn't copy (or no storage is set up); another try copies them. */
            failed_count: number;
            /** @description Learner copies made of newly imported auto-copy items. */
            auto_copied_count: number;
            files: components["schemas"]["CohortFile"][];
        };
        CohortFileCohortCopyResponse: {
            copied_count: number;
            /** @description Items this cohort already copied. */
            skipped_count: number;
            /** @description Uploads storage couldn't copy (or no storage is set up); another try copies them. */
            failed_count: number;
            /** @description Learner copies made of newly copied auto-copy items. */
            auto_copied_count: number;
            files: components["schemas"]["CohortFile"][];
        };
        CohortFileCohortCopyInput: {
            /** @description Another cohort the staff member can access. */
            source_cohort_id: number;
        };
        CurriculumFile: {
            id: number;
            curriculum_id: number;
            /** @enum {string} */
            kind: "file" | "link" | "doc";
            folder: string;
            /**
             * @description What each cohort's class copy starts as.
             * @enum {string}
             */
            visibility: "students" | "staff_only";
            title: string;
            description: string | null;
            /** @description Each cohort's copy also goes into every learner's own folder. */
            auto_copy_to_students: boolean;
            filename: string | null;
            content_type: string | null;
            file_size: number | null;
            external_url: string | null;
            /**
             * @description Classified from the link's address; null for files.
             * @enum {string|null}
             */
            link_provider: "google_doc" | "google_sheet" | "google_slides" | "google_drive" | "figma" | "notion" | "canva" | "loom" | "github" | "web" | null;
            previewable: boolean;
            /**
             * @description How `preview` shows the file; null for links.
             * @enum {string|null}
             */
            preview_mode: "pdf" | "image" | "audio" | "video" | "markdown" | "text" | "csv" | "download_only" | null;
            ready: boolean;
            ready_at: string | null;
            created_at: string;
            uploaded_by_name: string | null;
            /** @description Docs: send it back as `base_doc_version`. */
            doc_version: number | null;
            doc_updated_at: string | null;
            doc_updated_by_name: string | null;
            can_manage: boolean;
        };
        CurriculumFilesResponse: {
            files: components["schemas"]["CurriculumFile"][];
            folders: string[];
            storage_configured: boolean;
            /** @description Admins on a draft or active curriculum. */
            can_manage: boolean;
        };
        CurriculumFileResponse: {
            file: components["schemas"]["CurriculumFile"];
        };
        CurriculumFileUploadResponse: {
            file: components["schemas"]["CurriculumFile"];
            upload_url: string;
            fields: {
                [key: string]: string;
            };
        };
        CurriculumDocResponse: {
            file: components["schemas"]["CurriculumFile"];
            doc_content: string;
            /** @description Send it back as `base_doc_version`. */
            doc_version: number;
            doc_updated_at: string;
            doc_updated_by_name: string | null;
            can_edit_doc: boolean;
        };
        /** @description The doc was saved since `base_doc_version`; nothing was saved. Carries the latest state to load. */
        CurriculumDocConflictResponse: {
            error: string;
            file: components["schemas"]["CurriculumFile"];
            doc_content: string;
            /** @description Send it back as `base_doc_version`. */
            doc_version: number;
            doc_updated_at: string;
            doc_updated_by_name: string | null;
            can_edit_doc: boolean;
        };
        CurriculumFileUploadInput: {
            filename: string;
            content_type: string;
            file_size: number;
            title?: string;
            folder?: string;
            description?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            /** @description Not with `staff_only` (422). */
            auto_copy_to_students?: boolean;
        };
        CurriculumLinkCreateInput: {
            external_url: string;
            title?: string;
            folder?: string;
            description?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            /** @description Not with `staff_only` (422). */
            auto_copy_to_students?: boolean;
        };
        CurriculumDocCreateInput: {
            doc_content?: string;
            title?: string;
            folder?: string;
            description?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            /** @description Not with `staff_only` (422). */
            auto_copy_to_students?: boolean;
        };
        CurriculumFileUpdateInput: {
            title?: string;
            folder?: string;
            description?: string;
            /** @enum {string} */
            visibility?: "students" | "staff_only";
            /** @description Not with `staff_only` (422). */
            auto_copy_to_students?: boolean;
            /** @description Links only. */
            external_url?: string;
            /** @description Docs only. */
            doc_content?: string;
            /** @description Required to change a doc's content or title: the `doc_version` the editor loaded (409 when missing or stale). */
            base_doc_version?: number;
        };
        VoiceTranscriptionResponse: {
            raw_text: string;
            suggested_text: string;
            duration_seconds: number;
            warnings: string[];
        };
        MaintenanceStatusResponse: {
            active: boolean;
            message: string | null;
            /** Format: date-time */
            ends_at: string | null;
            retry_after: number | null;
            unknown?: boolean;
        };
        OptionalExtrasLesson: {
            id: number;
            title: string;
            module: {
                id: number;
                name: string;
            };
            required: boolean;
            blocks: {
                id: number;
                title?: string;
                /** @enum {string} */
                block_type: "video" | "recording";
            }[];
            /** @description Why a skipped lesson was left alone. */
            reason?: string;
        };
        OptionalExtrasResponse: {
            optional_extras: {
                /** @enum {string} */
                filter: "class_recordings" | "all";
                module_id?: number;
                video_count: number;
                lesson_count: number;
                lessons: components["schemas"]["OptionalExtrasLesson"][];
                skipped: components["schemas"]["OptionalExtrasLesson"][];
                /** @description Apply only: requested videos no longer in this curriculum, left alone. Omitted when none. */
                unavailable_video_count?: number;
                /** @description Apply only: true when the save collided with other writers (deadlock, lock wait or statement timeout). Nothing was saved and every lesson is in skipped. */
                busy?: boolean;
                /** @description The most videos one request may change. Apply refuses more with 422 code too_many_videos. */
                max_video_count?: number;
            };
        };
        AttendanceSummary: {
            absences: number;
            lates: number;
            excused: number;
            attendance_sessions_taken: number;
            absence_threshold?: number;
            at_or_over_attendance_threshold: boolean;
        };
        AttendanceSummaryResponse: {
            learners: {
                enrollment_id: number;
                user_id: number;
                full_name: string;
                absences: number;
                lates: number;
                excused: number;
                attendance_sessions_taken: number;
                absence_threshold?: number;
                at_or_over_attendance_threshold: boolean;
            }[];
        };
        AttendanceOccurrence: {
            office_hour_id: number;
            title: string;
            starts_at: string;
            class_date: string;
            recorded?: boolean;
        };
        AttendanceSchedule: {
            occurrences: components["schemas"]["AttendanceOccurrence"][];
            before: string | null;
        };
        AttendanceSession: {
            session: components["schemas"]["AttendanceOccurrence"];
            recorded: boolean;
            revision: string;
            roster: {
                enrollment_id: number;
                /** @enum {string} */
                status: "present" | "late" | "absent" | "excused";
                note: string | null;
                full_name: string;
            }[];
        };
        AttendanceHistory: {
            full_name: string;
            cohort_name: string;
            summary: components["schemas"]["AttendanceSummary"];
            history: {
                id: number;
                title: string;
                class_date: string;
                /** @enum {string} */
                status: "present" | "late" | "absent" | "excused";
            }[];
        };
        AttendanceNotifications: {
            notifications: {
                id: number;
                title: string;
                body: string;
                path: string;
                updated_at: string;
            }[];
        };
        CohortEmailHistoryPage: {
            deliveries: (components["schemas"]["CohortEmailHistoryDelivery"] | components["schemas"]["CohortEmailAnonymousHistoryDelivery"])[];
            next_cursor: string | null;
        };
        CohortEmailHistoryDelivery: {
            /** @enum {boolean} */
            scrubbed: false;
            /** @enum {string} */
            state: "planned" | "held" | "review_required" | "authorized" | "retryable_uncertain" | "accepted" | "skipped" | "failed" | "uncertain" | "cancelled" | "expired";
            recipient: {
                name: string;
                email: string;
            } | null;
            template_key: string;
            occurrence_key: string;
            /** @description The approved email's template name. */
            email_name: string | null;
            /**
             * @description How the email was occasioned. Manual sends were confirmed by school staff.
             * @enum {string}
             */
            source_kind: "fixed_schedule" | "event_trigger" | "manual" | "announcement";
            variant_key: string | null;
            /** @description A readable name for the variant's progress condition. */
            variant_label: string | null;
            /** Format: date-time */
            scheduled_at: string | null;
            /** Format: date-time */
            attempted_at: string | null;
            /** Format: date-time */
            settled_at: string | null;
            /** Format: date-time */
            accepted_at: string | null;
            /** @enum {string|null} */
            provider_feedback: "bounced" | "complained" | null;
            reason_label: string;
        };
        CohortEmailAnonymousHistoryDelivery: {
            /** @enum {boolean} */
            scrubbed: true;
            /** @enum {string} */
            state: "accepted" | "skipped" | "failed" | "uncertain" | "cancelled" | "expired";
        };
        CohortEmailTimeline: {
            /** @description School admins only. Recent confirmed manual sends, newest first. */
            manual_sends?: components["schemas"]["CohortEmailManualSend"][];
            /** Format: date-time */
            paused_at?: string | null;
            activation_version: number;
            draft_fingerprint: string | null;
            /** Format: date */
            cohort_start: string | null;
            /** Format: date */
            cohort_end: string | null;
            school_time_zone: string;
            /** @description The timeline includes a progress check-in and inactivity reminders are enabled for this cohort. */
            inactivity_reminder_overlap: boolean;
            send_window: components["schemas"]["CohortEmailSendWindow"];
            phases: {
                key: string;
                label: string;
                /** Format: date */
                start_date: string | null;
                /** Format: date */
                end_date: string | null;
            }[];
            entries: {
                key: string;
                template: {
                    id: number;
                    name: string;
                    version: number;
                    subject?: string;
                    body?: string;
                    trigger?: {
                        /** @enum {string} */
                        kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued" | "first_eligible_day" | "phase_week_end";
                        anchor?: string;
                        phase_key?: string;
                        weekday?: string;
                        week?: number;
                        offset_days?: number;
                        event?: string;
                    };
                    cutoff_rule?: {
                        /** @enum {string} */
                        kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued" | "first_eligible_day" | "phase_week_end";
                        anchor?: string;
                        phase_key?: string;
                        weekday?: string;
                        week?: number;
                        offset_days?: number;
                        event?: string;
                    };
                    /** @enum {string} */
                    category?: "optional" | "required_logistics";
                    audience_rule?: {
                        students: boolean;
                        staff: boolean;
                        include_pending_students: boolean;
                        progress_filter?: string | null;
                        threshold_percent?: number;
                    };
                    recipient_local?: boolean;
                    variant_keys?: string[];
                    /** @description The sender role the version signs with. */
                    signer_role?: {
                        key: string;
                        label: string | null;
                    };
                } | null;
                newer_template: {
                    id: number;
                    name: string;
                    version: number;
                    subject?: string;
                    body?: string;
                    trigger?: {
                        /** @enum {string} */
                        kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued" | "first_eligible_day" | "phase_week_end";
                        anchor?: string;
                        phase_key?: string;
                        weekday?: string;
                        week?: number;
                        offset_days?: number;
                        event?: string;
                    };
                    cutoff_rule?: {
                        /** @enum {string} */
                        kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued" | "first_eligible_day" | "phase_week_end";
                        anchor?: string;
                        phase_key?: string;
                        weekday?: string;
                        week?: number;
                        offset_days?: number;
                        event?: string;
                    };
                    /** @enum {string} */
                    category?: "optional" | "required_logistics";
                    audience_rule?: {
                        students: boolean;
                        staff: boolean;
                        include_pending_students: boolean;
                        progress_filter?: string | null;
                        threshold_percent?: number;
                    };
                    recipient_local?: boolean;
                    variant_keys?: string[];
                    /** @description The sender role the version signs with. */
                    signer_role?: {
                        key: string;
                        label: string | null;
                    };
                } | null;
                trigger: {
                    /** @enum {string} */
                    kind: "manual" | "first_enrollment" | "date_offset" | "previous_weekday" | "next_weekday" | "phase_weekday" | "personal_start" | "certificate_issued" | "first_eligible_day" | "phase_week_end";
                    anchor?: string;
                    phase_key?: string;
                    weekday?: string;
                    week?: number;
                    offset_days?: number;
                    event?: string;
                } | null;
                /** Format: date */
                date: string | null;
                /** Format: date */
                cutoff: string | null;
                /** @enum {unknown} */
                late_joiner_policy?: "skip" | "catch_up" | null;
                recipient_local: boolean;
                /** @enum {string} */
                category?: "optional" | "required_logistics";
                variants?: string[];
                /** @description The approved sender role and its resolved signature. Name and title are null while the role is unresolved. */
                signer?: {
                    role_key: string;
                    label: string | null;
                    name: string | null;
                    title: string | null;
                } | null;
                send_projections?: {
                    zone: string;
                    count: number;
                    /** Format: date-time */
                    send_at: string | null;
                    /** Format: date-time */
                    cutoff_at: string | null;
                }[];
                warnings: {
                    /** @enum {string} */
                    code: "date_shift" | "recipient_before_session" | "recipient_at_or_after_session" | "recipient_before_phase" | "recipient_at_or_after_phase" | "no_eligible_tick" | "first_open_access_help";
                    message?: string;
                    zone?: string;
                    count?: number;
                    /** Format: date */
                    school_date?: string;
                    /** Format: date */
                    recipient_date?: string;
                    /** Format: date-time */
                    session_at?: string;
                    /** Format: date-time */
                    phase_at?: string;
                    /** Format: date-time */
                    school_send_at?: string;
                    /** Format: date-time */
                    recipient_send_at?: string;
                }[];
                audience: {
                    students: number;
                    pending_students: number;
                    staff: number;
                } | null;
            }[];
            validation_errors: components["schemas"]["CohortEmailTemplateIssue"][];
            changes: {
                key: string;
                name: string;
                /** @enum {string} */
                kind: "added" | "removed" | "changed";
                /** Format: date */
                previous_date: string | null;
                /** Format: date */
                date: string | null;
                previous_version: number | null;
                version: number | null;
            }[];
            needs_reapproval: boolean;
            can_approve: boolean;
            last_approval: {
                revision: number;
                /** Format: date-time */
                approved_at: string;
                approved_by_id: number | null;
                active: boolean;
            } | null;
        };
        CohortEmailManualSend: {
            id: number;
            entry_key: string;
            name: string | null;
            /** @enum {string} */
            state: "planned" | "active" | "review_required" | "completed" | "expired" | "cancelled";
            /** Format: date-time */
            confirmed_at: string;
            /** @description Individually addressed deliveries planned so far. */
            recipients: number;
            /** @description Addressed deliveries that were skipped rather than sent (for example, not eligible). */
            skipped_recipients: number;
        };
        CohortEmailManualSendRequest: {
            entry_key: string;
            /** @description Generated once per confirmation. Retrying with the same id reuses the queued send. */
            client_request_id: string;
            /** @description The approved schedule revision the admin reviewed. */
            revision: number;
            activation_version: number;
        };
        CohortEmailOneOffSigner: {
            role_key: string;
            label: string | null;
            name: string | null;
            title: string | null;
        };
        /** @description People the email would address now. No identities. */
        CohortEmailOneOffAudienceCount: {
            students: number;
            staff: number;
        };
        CohortEmailOneOffAudience: {
            students: boolean;
            staff: boolean;
        };
        CohortEmailOneOff: {
            id: number;
            subject: string | null;
            body: string | null;
            message_digest: string | null;
            /** @enum {string|null} */
            category: "required_logistics" | "optional" | null;
            audience: components["schemas"]["CohortEmailOneOffAudience"];
            signer: {
                role_key: string | null;
                name: string | null;
                title: string | null;
            };
            /** @enum {string} */
            state: "planned" | "active" | "review_required" | "completed" | "expired" | "cancelled";
            /** Format: date-time */
            confirmed_at: string;
            /** Format: date-time */
            expires_at: string | null;
            /** @description Individually addressed deliveries by outcome. */
            counts: {
                queued: number;
                sent: number;
                needs_review: number;
                not_sent: number;
            };
            /** @description Unsent mail is held until a current admin confirms it again. */
            needs_confirmation: boolean;
        };
        CohortEmailOneOffOptions: {
            activation_version: number;
            archived: boolean;
            signers: components["schemas"]["CohortEmailOneOffSigner"][];
            audience: components["schemas"]["CohortEmailOneOffAudienceCount"];
            fields: string[];
            send_window: components["schemas"]["CohortEmailSendWindow"];
            validity_days: number;
            one_offs: components["schemas"]["CohortEmailOneOff"][];
        };
        CohortEmailOneOffDraft: {
            subject: string;
            /** @description Plain text. Fields: {first_name}, {cohort_name}, {school_name}, {sender_name}, {sender_title}, {sign_in_link}. */
            body: string;
            /** @enum {string} */
            category: "required_logistics" | "optional";
            /** @description school, or a role in this cohort mapped to the confirming admin. */
            signer_role_key: string;
            audience: components["schemas"]["CohortEmailOneOffAudience"];
        };
        CohortEmailOneOffConfirmRequest: {
            subject: string;
            /** @description Plain text. Fields: {first_name}, {cohort_name}, {school_name}, {sender_name}, {sender_title}, {sign_in_link}. */
            body: string;
            /** @enum {string} */
            category: "required_logistics" | "optional";
            /** @description school, or a role in this cohort mapped to the confirming admin. */
            signer_role_key: string;
            audience: components["schemas"]["CohortEmailOneOffAudience"];
            /** @description Generated once per confirmation. Retrying with the same id reuses the queued email. */
            client_request_id: string;
            activation_version: number;
            /** @description From the preview the admin reviewed. */
            preview_digest: string;
        };
        CohortEmailOneOffReconfirmRequest: {
            signer_role_key: string;
            activation_version: number;
            /** @description From the stored one-off message the admin reviewed. */
            message_digest: string;
        };
        CohortEmailOneOffPreview: {
            preview: {
                /** @description Escaped HTML. */
                subject: string;
                /** @description Escaped HTML with allowed links. */
                body: string;
                signature: {
                    name: string | null;
                    title: string | null;
                };
                /** @description HTML. */
                footer: string;
                /** @enum {string} */
                category: "required_logistics" | "optional";
                signer: components["schemas"]["CohortEmailOneOffSigner"];
            };
            audience: components["schemas"]["CohortEmailOneOffAudienceCount"];
            send_window: components["schemas"]["CohortEmailSendWindow"];
            preview_digest: string;
        };
        CohortEmailOneOffResult: {
            one_off: components["schemas"]["CohortEmailOneOff"];
            replayed: boolean;
        };
        CohortEmailManualSendResult: {
            manual_send: components["schemas"]["CohortEmailManualSend"];
            replayed: boolean;
        };
        CohortEmailScheduleApproval: {
            draft_fingerprint: string;
            activation_version: number;
            acknowledge_date_shift_warnings?: boolean;
        };
        CohortEmailTemplateAdoption: {
            draft_fingerprint: string;
            activation_version: number;
            entry_key: string;
            template_version_id: number;
        };
        LearningSkipDateItem: {
            id: number | null;
            school_id: number;
            cohort_id: number | null;
            /** @enum {string} */
            scope: "school" | "cohort";
            /** Format: date */
            skip_on: string;
            label: string | null;
            created_by_id?: number | null;
            /** Format: date-time */
            created_at?: string | null;
        };
        LearningSkipDateRequestedAdd: {
            /** Format: date */
            skip_on: string;
            label: string | null;
            cohort_id: number | null;
            /** @enum {string} */
            scope: "school" | "cohort";
        };
        LearningSkipDateSlotProjection: {
            schedule_item_key: string;
            release_day: number;
            /** Format: date */
            nominal_date: string;
            /** Format: date */
            previous_effective_date: string;
            /** Format: date */
            effective_date: string;
            changed: boolean;
            frozen: boolean;
            /** Format: date-time */
            frozen_at: string | null;
        };
        LearningSkipDateLessonProjection: {
            schedule_item_key: string;
            lesson_id: number;
            title: string;
            release_day: number;
            /** Format: date */
            nominal_date: string;
            /** Format: date */
            previous_effective_date: string;
            /** Format: date */
            effective_date: string;
            changed: boolean;
            frozen: boolean;
            /** Format: date-time */
            frozen_at: string | null;
        };
        LearningSkipDateWindowProjection: {
            schedule_item_key: string;
            week_number: number;
            /** Format: date-time */
            nominal_close_at: string;
            /** Format: date-time */
            previous_effective_close_at: string;
            /** Format: date-time */
            effective_close_at: string;
            changed: boolean;
            frozen: boolean;
            /** Format: date-time */
            frozen_at: string | null;
            shortened: boolean;
        };
        LearningSkipDateModuleProjection: {
            module_id: number;
            module_name: string;
            schedule_days: string;
            /** Format: date */
            nominal_start_date: string;
            /** Format: date */
            effective_first_slot_date: string | null;
            /** Format: date */
            effective_last_slot_date: string | null;
            slots: components["schemas"]["LearningSkipDateSlotProjection"][];
            lessons: components["schemas"]["LearningSkipDateLessonProjection"][];
            submission_windows: components["schemas"]["LearningSkipDateWindowProjection"][];
        };
        LearningSkipDateConflict: {
            code: string;
            /** @enum {string} */
            severity: "blocking" | "warning";
            cohort_id: number;
            cohort_name: string;
            module_id: number | null;
            lesson_id: number | null;
            schedule_item_key: string | null;
            date: string | null;
            conflicting_date: string | null;
            message: string;
        };
        LearningSkipDateShorteningWarning: {
            cohort_id: number;
            cohort_name: string;
            module_id: number;
            module_name: string;
            week_number: number;
            schedule_item_key: string;
            /** Format: date-time */
            previous_close_at: string;
            /** Format: date-time */
            proposed_close_at: string;
            affected_learners_count: number;
            message: string;
        };
        LearningSkipDateCohortProjection: {
            cohort_id: number;
            cohort_name: string;
            course_delivery: string;
            /** Format: date */
            cohort_start_date: string | null;
            /** Format: date */
            cohort_end_date: string | null;
            eligible: boolean;
            ineligible_reason: string | null;
            modules: components["schemas"]["LearningSkipDateModuleProjection"][];
            conflicts: components["schemas"]["LearningSkipDateConflict"][];
            shortening_warnings: components["schemas"]["LearningSkipDateShorteningWarning"][];
            changed_items_count: number;
            frozen_items_count: number;
        };
        LearningSkipDateSummary: {
            affected_cohorts_count: number;
            evaluated_cohorts_count: number;
            changed_slots_count: number;
            changed_lessons_count: number;
            changed_windows_count: number;
            frozen_items_count: number;
            conflicts_count: number;
            blocking_conflicts_count: number;
            shortening_warnings_count: number;
        };
        LearningSkipDatesIndexResponse: {
            feature_enabled: boolean;
            school_time_zone: string;
            /** Format: date */
            today: string;
            /** Format: date-time */
            evaluated_at: string;
            skip_dates: components["schemas"]["LearningSkipDateItem"][];
            cohorts: components["schemas"]["LearningSkipDateCohortProjection"][];
        };
        LearningSkipDatesPreviewResponse: {
            feature_enabled: boolean;
            school_time_zone: string;
            /** Format: date-time */
            evaluated_at: string;
            /** Format: date */
            cutoff_date: string;
            fingerprint: string;
            can_apply: boolean;
            requires_conflict_confirmation: boolean;
            requires_shortening_confirmation: boolean;
            requested_changes: {
                add: components["schemas"]["LearningSkipDateRequestedAdd"][];
                remove: components["schemas"]["LearningSkipDateItem"][];
            };
            resulting_skip_dates: components["schemas"]["LearningSkipDateItem"][];
            summary: components["schemas"]["LearningSkipDateSummary"];
            cohorts: components["schemas"]["LearningSkipDateCohortProjection"][];
            conflicts: components["schemas"]["LearningSkipDateConflict"][];
            shortening_warnings: components["schemas"]["LearningSkipDateShorteningWarning"][];
        };
        LearningSkipDatesApplyResponse: {
            /** Format: date-time */
            applied_at: string;
            applied_adjustments_count: number;
            feature_enabled: boolean;
            school_time_zone: string;
            /** Format: date */
            today: string;
            skip_dates: components["schemas"]["LearningSkipDateItem"][];
            cohorts: components["schemas"]["LearningSkipDateCohortProjection"][];
            summary: components["schemas"]["LearningSkipDateSummary"];
            conflicts: components["schemas"]["LearningSkipDateConflict"][];
            shortening_warnings: components["schemas"]["LearningSkipDateShorteningWarning"][];
        };
        LearningSkipDatesPreviewRequest: {
            /** @description Omit for a school-wide review. A cohort request can edit only that cohort's dates. */
            cohort_id?: number | null;
            add?: {
                /**
                 * Format: date
                 * @description Calendar date in the school's time zone.
                 */
                skip_on: string;
                label?: string | null;
                /** @description Inherits the requested cohort when set at the top level. Otherwise omit for a school holiday. */
                cohort_id?: number | null;
            }[];
            /** @description IDs of scheduled skip dates to remove within the requested scope. */
            remove_ids?: number[];
        };
        LearningSkipDatesApplyRequest: components["schemas"]["LearningSkipDatesPreviewRequest"] & {
            /** @description Fingerprint from the preview of this exact batch. */
            fingerprint: string;
            /**
             * Format: date
             * @description School-local cutoff date returned by the preview.
             */
            cutoff_date?: string;
            /** @default false */
            confirm_conflicts: boolean;
            /** @default false */
            confirm_shortening: boolean;
        };
        LearningSkipDatesApplyConflict: components["schemas"]["LearningSkipDatesStaleError"] | components["schemas"]["LearningSkipDatesBusyError"];
        LearningSkipDatesBusyError: {
            error: string;
            /** @constant */
            code: "busy";
        };
        LearningSkipDatesStaleError: {
            error: string;
            /** @constant */
            code: "stale_preview";
            preview?: components["schemas"]["LearningSkipDatesPreviewResponse"];
        };
        LearningSkipDatesValidationError: {
            error: string;
            code: string;
            conflicts?: components["schemas"]["LearningSkipDateConflict"][];
            shortening_warnings?: components["schemas"]["LearningSkipDateShorteningWarning"][];
        };
        CohortEmailDispatchStatus: {
            /** Format: date-time */
            paused_at: string | null;
            in_flight_count: number;
            current_queued_count: number;
        };
        CohortEmailAttentionItem: {
            id: number;
            reason_code: string;
            /** Format: date-time */
            cutoff_at: string | null;
            /** Format: date-time */
            resolved_at: string | null;
            resolution_code: string | null;
            delivery_id: number | null;
            prior_state: string | null;
            recipient_name: string | null;
            template_name: string | null;
            requires_duplicate_ack: boolean;
            can_reapprove: boolean;
            can_reconfirm_one_off: boolean;
            can_reconfirm_update: boolean;
            announcement_id: number | null;
            can_resolve_separately: boolean;
            can_record_replacement: boolean;
            outcome_version: string | null;
            /** @description Set when the item is about a cohort Update's email. A current school admin confirms it again from that Update. */
            update_email: {
                update_id: number;
                /** @description True when the email signs as the school rather than a staff role. */
                school_signed: boolean;
                /** @description True when the delivery has no eligible send tick before cutoff (for example, blocked by quiet hours or send window). */
                no_eligible_tick?: boolean;
            } | null;
        };
        CohortEmailAttention: {
            actionable: boolean;
            /** Format: date-time */
            paused_at: string | null;
            school_time_zone: string;
            items: components["schemas"]["CohortEmailAttentionItem"][];
        };
        CohortEmailAttentionResolution: {
            /** @enum {string} */
            resolution_code: "resolved_separately";
        } | {
            /** @enum {string} */
            resolution_code: "replaced_with_one_off";
            outcome_version: string;
            reconciled_prior_outcome?: boolean;
            acknowledge_duplicate_risk?: boolean;
        };
        AiPublicDisclosure: {
            /** @enum {string} */
            feature_key: "grading" | "study_helper";
            /** @enum {string} */
            status: "active" | "retired";
            policy_version: string;
            /** Format: date */
            effective_on: string;
            disclosure_summary: string;
            school_slug: string;
        };
        AiPublicDisclosuresResponse: {
            disclosures: components["schemas"]["AiPublicDisclosure"][];
        };
        /** @description Minimal response returned to an AgentPostingToken without read scope so write-only keys cannot read help request details. */
        AgentHelpRequestReplyResponse: {
            help_request: {
                id: number;
                /** @enum {string} */
                status: "open" | "acknowledged" | "resolved" | "canceled";
                /** Format: date-time */
                updated_at: string;
            };
            reply: {
                id: number;
            };
            replayed: boolean;
        };
        HelpRequestReplyCreateResponse: components["schemas"]["HelpRequestReplyResponse"] | components["schemas"]["AgentHelpRequestReplyResponse"];
        /** @description Minimal response returned to an AgentPostingToken without read scope so write-only keys cannot read submission contents. */
        AgentSubmissionGradeResponse: {
            submission: {
                id: number;
                grade: string | null;
                /** Format: date-time */
                updated_at: string;
            };
        };
        SubmissionGradeResponse: components["schemas"]["SubmissionResponse"] | components["schemas"]["AgentSubmissionGradeResponse"];
        /** @enum {string|null} */
        ReviewOffer: "project" | "check_card" | "none" | null;
        CourseCheckoutList: {
            buyer?: {
                id: number;
                email: string;
                community_policy: {
                    version: string;
                    accepted: boolean;
                };
            };
            purchases: {
                id: number;
                cohort_id: number;
                /** @enum {string} */
                payment_state?: "processing" | "needs_help";
                checkout_closed?: boolean;
            }[];
            available_cohort_ids?: number[];
            enrolled_cohort_ids?: number[];
        };
        CoursePaymentCheck: {
            revision: number;
            can_resolve: boolean;
            findings: string[];
        };
        CoursePaymentResolution: {
            resolved: boolean;
            /** @enum {unknown} */
            checkout_state: "paid" | "pending" | "refunded" | "disputed" | "failed" | "expired" | "starting" | "setup_failed" | "needs_attention" | "processing" | "needs_help";
            resolved_at?: string;
            refunded_attempts?: {
                [key: string]: string;
            };
            failed_attempts?: string[];
        };
    };
    responses: {
        /** @description ApiError */
        401: {
            headers: {
                [name: string]: unknown;
            };
            content: {
                "application/json": components["schemas"]["ApiError"];
            };
        };
        /** @description ApiError */
        403: {
            headers: {
                [name: string]: unknown;
            };
            content: {
                "application/json": components["schemas"]["ApiError"];
            };
        };
        /** @description ApiRequestError */
        404: {
            headers: {
                [name: string]: unknown;
            };
            content: {
                "application/json": components["schemas"]["ApiNotFoundError"];
            };
        };
        /** @description ApiRequestError */
        422: {
            headers: {
                [name: string]: unknown;
            };
            content: {
                "application/json": components["schemas"]["ApiRequestError"];
            };
        };
        /** @description ApiRateLimitError */
        429: {
            headers: {
                [name: string]: unknown;
            };
            content: {
                "application/json": components["schemas"]["ApiTooManyRequestsError"];
            };
        };
    };
    parameters: never;
    requestBodies: never;
    headers: {
        CalendarPrivateCacheControl: "private, no-store";
        CalendarNoReferrer: "no-referrer";
        CalendarNosniff: "nosniff";
        CalendarRetryAfter: number;
    };
    pathItems: never;
}
export type $defs = Record<string, never>;
export interface operations {
    getLearnerCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Current subscription status and generation */
            200: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionStatus"];
                };
            };
        };
    };
    issueLearnerCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CalendarSubscriptionGeneration"];
            };
        };
        responses: {
            /** @description Current subscription status and generation with the private URL shown once */
            201: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionLink"];
                };
            };
            /** @description Subscription unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Subscription generation is stale */
            409: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
        };
    };
    revokeLearnerCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CalendarSubscriptionGeneration"];
            };
        };
        responses: {
            /** @description Current subscription status and generation */
            200: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionStatus"];
                };
            };
            /** @description Subscription unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Subscription generation is stale */
            409: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
        };
    };
    rotateLearnerCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CalendarSubscriptionGeneration"];
            };
        };
        responses: {
            /** @description Current subscription status and generation with the private URL shown once */
            201: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionLink"];
                };
            };
            /** @description Subscription unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Subscription generation is stale */
            409: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
        };
    };
    getTeachingCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Current subscription status and generation */
            200: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionStatus"];
                };
            };
        };
    };
    issueTeachingCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CalendarSubscriptionGeneration"];
            };
        };
        responses: {
            /** @description Current subscription status and generation with the private URL shown once */
            201: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionLink"];
                };
            };
            /** @description Subscription unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Subscription generation is stale */
            409: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
        };
    };
    revokeTeachingCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CalendarSubscriptionGeneration"];
            };
        };
        responses: {
            /** @description Current subscription status and generation */
            200: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionStatus"];
                };
            };
            /** @description Subscription unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Subscription generation is stale */
            409: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
        };
    };
    rotateTeachingCalendarSubscription: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the account has multiple active schools. */
                "X-School-Slug"?: string;
            };
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CalendarSubscriptionGeneration"];
            };
        };
        responses: {
            /** @description Current subscription status and generation with the private URL shown once */
            201: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionLink"];
                };
            };
            /** @description Subscription unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Subscription generation is stale */
            409: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
        };
    };
    getPrivateCalendarFeed: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Private iCalendar snapshot */
            200: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "text/calendar": string;
                };
            };
            /** @description Calendar unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarSubscriptionError"];
                };
            };
            /** @description Request limit exceeded */
            429: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    "Retry-After": components["headers"]["CalendarRetryAfter"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CalendarFeedThrottle"];
                };
            };
        };
    };
    headPrivateCalendarFeed: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Private iCalendar snapshot headers */
            200: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Calendar unavailable */
            404: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Request limit exceeded */
            429: {
                headers: {
                    "Cache-Control": components["headers"]["CalendarPrivateCacheControl"];
                    "Referrer-Policy": components["headers"]["CalendarNoReferrer"];
                    "X-Content-Type-Options": components["headers"]["CalendarNosniff"];
                    "Retry-After": components["headers"]["CalendarRetryAfter"];
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    createPlatformObserverInvitation: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    /** Format: email */
                    email: string;
                };
            };
        };
        responses: {
            /** @description Pending observer invitation acknowledged */
            202: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ObserverInvitationResponse"];
                };
            };
        };
    };
    searchEverything: {
        parameters: {
            query?: {
                /** @description Two characters minimum; simple full-text prefix matching. */
                q?: string;
            };
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Authorized results grouped by type */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["SearchResponse"];
                };
            };
        };
    };
    getAccessibleCohorts: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Accessible cohort summaries; excludes student lists and management details. */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AccessibleCohortsResponse"];
                };
            };
        };
    };
    configurePrivateMeetings: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["ConfigurePrivateMeetings"];
            };
        };
        responses: {
            /** @description Meetings configured */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["PrivateMeetingConfigCreated"];
                };
            };
            /** @description Required parameter missing */
            400: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description School admin access and an eligible host required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Cohort or instructor unavailable */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Conflicting configuration */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Invalid configuration or cohort unavailable for scheduling */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiRequestError"];
                };
            };
        };
    };
    getCourseReceipt: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The signed-in student’s hosted payment receipt */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CourseReceiptResponse"];
                };
            };
        };
    };
    getCohortSetupChecklist: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Current setup status */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CohortSetupChecklist"];
                };
            };
            /** @description School-scoped teaching access required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Cohort setup checklist unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    updateCohortSetupDates: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CohortSetupDatesUpdate"];
            };
        };
        responses: {
            /** @description Updated setup status */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CohortSetupChecklist"];
                };
            };
            /** @description School admin access required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Cohort setup checklist unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Dates are invalid for this cohort */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiValidationError"];
                };
            };
        };
    };
    getCohortScheduleSetup: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Schedule setup */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CohortScheduleSetup"];
                };
            };
            /** @description School-scoped teaching access and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Cohort or draft unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    activateCohortSetupSession: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["ActivateCohortSetupSession"];
            };
        };
        responses: {
            /** @description The event ID for both first activation and repeat requests */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CohortSetupSessionActivated"];
                };
            };
            /** @description School-scoped teaching access, enabled class templates and an eligible host required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Cohort or draft unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Missing confirmation, invalid join URL or invalid schedule */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiRequestError"];
                };
            };
        };
    };
    discardCohortSetupSession: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                cohort_id: number;
                id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Draft removed */
            204: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description School-scoped teaching access and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Cohort or draft unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Session already activated. Manage it from the schedule. */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
        };
    };
    listClassTemplates: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Class template library */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ClassTemplateLibrary"];
                };
            };
            /** @description School admin and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    createClassTemplate: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["ClassTemplateWrite"];
            };
        };
        responses: {
            /** @description Template version saved */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ClassTemplateSaved"];
                };
            };
            /** @description School admin and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Template or curriculum unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Invalid template or cohort setup */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    archiveClassTemplate: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Archived */
            204: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description School admin and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Template or curriculum unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Template version is stale */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    versionClassTemplate: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["ClassTemplateWrite"];
            };
        };
        responses: {
            /** @description Template version saved */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ClassTemplateSaved"];
                };
            };
            /** @description School admin and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Template or curriculum unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Template version is stale */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Invalid template or cohort setup */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    createCohortFromTemplate: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["ClassTemplateCohortRequest"];
            };
        };
        responses: {
            /** @description Previously created draft */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Draft cohort created */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description School admin and enabled class templates required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Template or curriculum unavailable in the selected school */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Draft deleted, inputs changed, or another write was in progress */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Invalid template or cohort setup */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    clone_curriculum: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    name: string;
                    client_request_id: string;
                };
            };
        };
        responses: {
            /** @description Previously completed request */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Independent clone created */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Admin required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Source or previous clone not found */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Busy or request ID reused with different options */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Invalid options */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    clone_module: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    name: string;
                    client_request_id: string;
                    curriculum_id: number;
                    position: number;
                };
            };
        };
        responses: {
            /** @description Previously completed request */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Independent clone created */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Admin required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Source or previous clone not found */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Busy or request ID reused with different options */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Invalid options */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    clone_cohort: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    name: string;
                    client_request_id: string;
                    /** Format: date */
                    start_date: string;
                    clone_curriculum: boolean;
                } | {
                    name: string;
                    client_request_id: string;
                    /** Format: date */
                    start_date: string;
                    /** Format: date */
                    end_date?: string;
                    staff_ids: number[];
                    /** @constant */
                    staff_confirmed: true;
                };
            };
        };
        responses: {
            /** @description Previously completed request */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Independent clone created */
            201: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AuthoringCloneResult"];
                };
            };
            /** @description Admin required */
            403: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Source or previous clone not found */
            404: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Busy or request ID reused with different options */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
            /** @description Invalid options */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    updateTimeZonePreference: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    time_zone: string | null;
                    /** @enum {string} */
                    time_zone_source: "auto" | "manual";
                    explicit?: boolean;
                };
            };
        };
        responses: {
            /** @description Account time zone */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["TimeZonePreference"];
                };
            };
            /** @description Invalid time zone preference */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content?: never;
            };
        };
    };
    acceptCheckoutGuidelines: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    version: string;
                    accepted: boolean;
                };
            };
        };
        responses: {
            /** @description Guidelines accepted */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CommunityPolicyResponse"];
                };
            };
        };
    };
    listCourseCheckouts: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Current student purchases */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CourseCheckoutList"];
                };
            };
        };
    };
    createCourseCheckout: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    cohort_id: number;
                    purchase_terms_version?: string | null;
                    confirmed_adult?: boolean;
                };
            };
        };
        responses: {
            /** @description Stripe Checkout URL for the learner */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CourseCheckoutCreateResponse"];
                };
            };
            /** @description Cohort seat cap reached, price changed while checkout started, or an accepted checkout is already open under earlier terms */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CourseCheckoutConflictError"];
                };
            };
            /** @description Checkout unavailable or current course purchase terms and 18-or-older confirmation required */
            422: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CourseCheckoutUnprocessableError"];
                };
            };
        };
    };
    getCourseCheckoutStatus: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: string;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Local checkout and fulfillment status */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CourseCheckoutStatusResponse"];
                };
            };
        };
    };
    getMaintenanceStatus: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Current platform maintenance status */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["MaintenanceStatusResponse"];
                };
            };
        };
    };
    getSession: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Current session payload */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["SessionResponse"];
                };
            };
        };
    };
    previewOptionalExtras: {
        parameters: {
            query?: {
                /** @description Limit to one module of the curriculum. */
                module_id?: number;
                /** @description class_recordings (default): only videos with a video_url. all: every video and recording. */
                filter?: "class_recordings" | "all";
            };
            header?: never;
            path: {
                curriculum_id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Successful response */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["OptionalExtrasResponse"];
                };
            };
        };
    };
    applyOptionalExtras: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                curriculum_id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    block_ids: number[];
                    module_id?: number;
                    /** @enum {string} */
                    filter?: "class_recordings" | "all";
                };
            };
        };
        responses: {
            /** @description Successful response */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["OptionalExtrasResponse"];
                };
            };
        };
    };
    listPublicAiDisclosures: {
        parameters: {
            query?: {
                /** @description Optional known public hostname when calling the API directly without an Origin header. */
                host?: string;
            };
            header?: {
                /** @description Optional school selector for authenticated multi-school callers. */
                "X-School-Slug"?: string;
            };
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description School-scoped AI feature disclosures (empty array when none are approved or retained) */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["AiPublicDisclosuresResponse"];
                };
            };
        };
    };
    checkPayment: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Payment review */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CoursePaymentCheck"];
                };
            };
            403: components["responses"]["403"];
            404: components["responses"]["404"];
            /** @description The payment alert has changed */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            /** @description Stripe could not confirm the payment */
            503: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
        };
    };
    resolvePayment: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                id: number;
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": {
                    revision: number;
                    note: string;
                };
            };
        };
        responses: {
            /** @description Payment review */
            200: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CoursePaymentResolution"];
                };
            };
            403: components["responses"]["403"];
            404: components["responses"]["404"];
            /** @description The payment alert has changed */
            409: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
            422: components["responses"]["422"];
            /** @description Stripe could not confirm the payment */
            503: {
                headers: {
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["ApiError"];
                };
            };
        };
    };
}
type WithRequired<T, K extends keyof T> = T & {
    [P in K]-?: T[P];
};
