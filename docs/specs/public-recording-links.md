# Public recording links and watch stats

Draft for review · January 1, 2027

A teacher wants to send one class video to a guest. The guest opens the link on a phone and taps Play without creating an account. Staff can see how many times students played the video in class and how many plays came through the link. Everything stays private until the school and a staff member both opt in.

## Five decisions for approval

1. **Who can share, and for how long?** Start with every school off. A platform owner enables a school. Its admins and assigned instructors can then share a published recording after confirming permission. Anyone can forward the link. Staff can replace or cancel it. Switching the school off cancels all links permanently. An upload URL already issued can still work for up to five minutes.
2. **Should guests see the title?** I recommend showing only “Class recording.” Internal titles can identify students. Staff should also check the video and upload filename, which guests can see in the video URL.
3. **Should student play counts depend on the public-links switch?** I recommend one school switch for both in the first release. Once enabled, staff get counts even for recordings they keep private. Schools that leave it off keep their existing progress reports.
4. **What counts as a play?** Count five seconds of playback or the whole clip if shorter. Pausing and resuming counts once. Replaying after the end counts again. Show students by name in the course. Count public plays anonymously, even for someone signed in elsewhere.
5. **Which videos and devices first?** Support uploads and embeddable YouTube videos on the web, including phone browsers. YouTube controls its own copy. Label counts “Web plays” and leave native apps for later. Show “Play count unavailable” for other hosts. A click alone tells us nothing about playback.

**Example** — A student plays twice in the course. A guest opens the link twice but plays once. Staff see **3 web plays**, the student's name with **2**, and **1 anonymous play**. Opening the link gives no course credit.

---

## Starting point and scope

Checked against `00e92d3f` on January 1. [Product vision](../PRODUCT_VISION.md) favors hosted recordings while keeping legacy links. The [recording model](../../api/app/models/recording.rb) ties each video to a cohort and distinguishes draft and published. [Recording actions](../../api/app/controllers/api/v1/recordings_controller.rb) require authentication. Keep those routes private.

The [staff detail page](../../api/app/services/record_detail/recording_page.rb) already paginates learners with progress. The [schema](../../api/db/schema.rb) requires a user on each watch progress row and makes the user/recording pair unique. The [progress controller](../../api/app/controllers/api/v1/watch_progresses_controller.rb) awards learning credit. Neither progress nor a first-start activity tells us how many times someone played a video. Start at zero on rollout. Keep the existing progress and completion reports separate.

## Staff workflow and school boundaries

* Add `public_recording_links` to [school switches](../../api/app/services/feature_switches.rb) as school-only, owner-enabled, false by default for existing and future schools. School admins can disable it. Reject cohort overrides. Require an active school, explicit ownership, this switch and effective Recordings access for new stats collection and sharing. No legacy or implicit school fallback. Private course access continues unchanged when this switch is off.
* On the staff recording detail page, show **Share with a link** off for an eligible, unshared video. Explain why a draft or unsupported video cannot be shared. Hide new controls and stats when disabled. A teacher can see counts for a private recording even if they never share it.
* Before enabling, explain what guests can see. Use the generic heading “Class recording” to avoid publishing names in the internal title. Warn that the video itself may show people, names, screens or private discussions. Require explicit permission confirmation. Cancel leaves it private. Explain the host's access rules for YouTube. For uploads, warn that the media URL contains the class number and filename.
* Show **Copy link**, **Replace link** and **Turn off** while shared. Confirm replacement, give copy feedback and allow manual selection when clipboard access fails. Wait for saved state before showing success. Reload state on conflicts. Keep the last confirmed state and offer retry on failure.
* Use dedicated authenticated endpoints under the cohort recording for sharing and stats. Check active membership, school-scoped cohort, recording and teaching permission on every request. Deny learners, observers, unrelated staff and other schools. Never accept sharing fields through normal edit, copy, upload or bulk publish. Never include the secret in list, detail, search, audit, student or progress payloads.
* Issue a random 32-byte base64url token per enable or replace. Index a unique SHA-256 digest for lookup. Keep an encrypted copy solely for authorized staff to copy again. Use a version precondition for stale edits. Record actor, recording, action and time in the school audit trail without the token. Serialize mutations against school settings, cohort and recording in that order. A stale confirmation cannot re-enable a revoked link.
* Remove the grant on switch-off, unpublish, source replacement or deletion. Invalidate all affected grants transactionally when school sharing or effective Recordings is turned off. Republish and re-enable start private. Inactive school slugs always fail closed. Revoke before taking a school out of service. Link changes preserve play totals.

## Guest playback

Use a separate static web entry at `/watch#<token>`. The fragment stays out of the HTTP request to the site. Send it only in filtered JSON POST bodies to the public resolve and play endpoints, with credentials omitted. Never use the app session or a request school selector. Derive school and recording solely from the grant. Recheck the grant, school activation and settings, matching cohort and recording ownership, publication and approved source on every operation. Missing, malformed, disabled, replaced and revoked links return the same generic 404. Show “This recording is unavailable” without a sign-in prompt. Network failures offer retry.

Serve only the player, generic heading, anonymous counting notice and privacy link. Omit the catalog, internal title, description, lesson context, roster, staff, Hafa Class recommendations and progress. Use native controls, keyboard focus, inline playback, fullscreen and available captions. No autoplay. Set noindex and nofollow in the document and response, no-referrer, private no-store and no service-worker caching. Omit from sitemaps. Anyone with the link can watch. Search directives provide no access control.

Keep this entry outside Clerk, the app shell, PostHog, session replay and error reporting. Never initialize analytics, even on invalid links, under the default school or when navigating back. [PR #878](https://github.com/Shimizu-Technology/csg-learning-platform/pull/878) addresses analytics by school. The guest route must work independently of that change.

| Source | Delivery and counting |
| --- | --- |
| Uploaded | Check the live link, school and exact object through the storage grant checks before issuing a five-minute presigned S3 URL. The browser requests bytes directly from S3. The object path includes the numeric cohort ID and original upload filename. Do not share uploads whose filenames disclose private information. |
| YouTube | Parse only approved YouTube hosts and a valid single video ID. Build a privacy-enhanced embed after a user action, with the site origin as its referrer. YouTube may show related videos inside the player after playback. [Setting `rel=0`](https://developers.google.com/youtube/player_parameters#rel) limits them to the same channel. Validate the iframe window and origin on player messages. Count advancing playback only. If embedding is blocked, explain that playback is unavailable. The original provider URL can still work after revocation. |
| Vimeo, Loom, direct, other external | Leave existing signed-in links intact. No public grant, arbitrary iframe, redirect or inferred play. Revisit each once the player can measure it reliably. |

For uploads, request a fresh URL near expiry only while playing. Keep it in reserve until resume or a media error so playback continues uninterrupted. Renew on resume after a long pause. Preserve position and the play ID. Stop on denied renewal. Revocation immediately stops new URLs. Already issued URLs can start new requests until their five-minute expiry. In-flight transfers, buffered bytes and saved copies may outlive that window. YouTube needs no renewal.

## Counting and privacy

1. Start a fresh random play ID in memory on user-initiated playback. Accumulate wall time only while the media clock advances normally. Exclude seeks, stalls, preload, paused time and player errors. For a clip under five seconds, count one play at the end if the viewer watched the whole clip without seeking. They can pause and resume. Ignore page loads, previews, thumbnail fetches and progress heartbeats.
2. Submit once when qualified. Reuse the ID on retries, pause/resume, seeks and URL renewal. A deliberate replay after ending or a fresh page load followed by qualifying playback starts a new play. No persistent viewer identifier. A lost report can undercount. A scripted client can overcount. Counts are estimates and must never drive grades or attendance.
3. Count signed-in plays only through the authenticated web recording player with current student read access to that published recording. Derive the user from authentication. Reject staff previews and observers. Lesson links opening that player count. Independent lesson blocks, native players and views on the host's own site are excluded. Public play submissions ignore account state and cannot write progress, activity or watch credit.
4. Store plays separately with school, recording, random play ID, time, channel and optional student ID. Enforce uniqueness per recording and play ID in the database, plus composite school ownership constraints and channel checks. Public rows must have no user. Deduplicate concurrent submissions atomically. Delete rows with the recording. Remove personal attribution on account deletion, keeping those counts under “Former students” separately from public plays. Follow existing school retention and deletion rules for learning records.
5. Show total, signed-in and anonymous plays plus a paginated name/count breakdown for students still visible to that teacher. Group inaccessible former students without names. Aggregate independently of progress pagination. Show zero for supported videos with no plays. Label scope and start date. Never imply unique anonymous viewers or completion.

Update [the privacy notice](../../web/src/pages/Legal.tsx) before rollout. Explain named course plays, anonymous public counts, retention, forwarding, and provider processing when loading YouTube. Show a short notice before Play. No raw IPs, user agents, geolocation, fingerprints or cookies in play records. Filter tokens, signed URLs and request addresses from application logs, traces and errors. Verify hosting and proxy log handling before activation. Do not promise anonymity from a third-party video host.

Apply limits before expensive lookups. Use trusted client address resolution and a rotating keyed digest in short-lived rate buckets only. Start with 60 resolve/refresh requests and 30 play reports per minute per address, plus 300 of each per minute per valid grant. Return 429 with Retry-After. Use the [existing limiter](../../api/lib/api_rate_limits.rb) and a shared counter store before scaling across processes. Ignore known bot, preview and prefetch traffic for counts. The player measures the five seconds. The API deduplicates play IDs and trusts player timing. Test shared campus connections. Adjust limits from aggregate rejection rates.

## Acceptance plan

All journeys are required. Use two synthetic schools, separate cohorts, an assigned instructor, an unrelated instructor, an observer, a learner and a signed-out phone. Include two uploads, a short clip, a draft and each external source. Use local test storage and simulated provider events for automation. Record actual provider and range playback separately. Run web journeys at 390 and 1280 px in Chromium and WebKit. Save sanitized screenshots, keyboard and touch results, network observations and persisted counts for the tested revision.

### Phase 1 · sharing and withdrawal

1. **Admin, desktop** — Start with both schools off. Enable one as owner. Try a cohort override and a request from the other school. Only the selected school gets controls. Neither has a public recording yet.
2. **Instructor, phone** — Open a published recording, cancel the warning, then confirm and copy. Reload and copy the same link. Drafts, unrelated staff and unsupported sources cannot issue a link, including through direct API calls.
3. **Guest, phone** — Open the link in a clean browser and start an upload in one tap without instructions. Seek, pause past expiry and resume. Verify the only class metadata in the network response is the S3 object path. Check for account requests and analytics. Verify a valid YouTube embed and a blocked one.
4. **Instructor and guest, desktop** — Replace a link while it is open. The old link and renewal fail. The new link works. Disable, re-enable, unpublish and republish. No old link recovers. Repeat with school shutdown and deletion. Verify the private student route still enforces enrollment.

### Phase 2 · play counts

1. **Learner, desktop** — Play four seconds, pause and seek. Count stays zero. Play another second, resume and renew. Count stays one. Replay after ending for a second play. Check the learner's name and independent progress in staff view.
2. **Guest, phone** — Open twice and watch once with an existing signed-in session. Verify the three-play example above. Public activity never changes the student's progress. Pause a four-second clip halfway, resume and finish. Expect one play. Repeat with a seek past the middle and expect none. Check YouTube too. A link click alone adds nothing.
3. **Admin, desktop** — Check totals across two pages of learners, a removed learner, zero plays and unsupported media. Concurrent retries add one. Invalid, bot and throttled reports add none. Confirm school isolation, deletion behavior and redacted logs.

## Release and risk

The irreversible step is giving someone access to the video. Confirm permission, review the public data boundary and privacy wording, test revocation races and verify log redaction before rollout. Require separate migration approval before merge. Deploy additive schema first with all switches off. Check the web entry and API together before explicit school opt-in. For rollback, disable and revoke first, then revert clients and API. Preserve collected data under the retention policy. No automatic publishing, historical estimates, public directory, viewer identification, download protection or native app changes in this release.
