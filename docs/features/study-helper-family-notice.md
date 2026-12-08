# Study helper family notice (draft)

> **Draft. Not sent.** Leon sends this to the parent or guardian of each learner aged 13 to 17 before that learner can use the study helper. Once it's sent, staff set the learner's study helper readiness to "13-17, family notified" with the date it went out.

The list of what's sent must match the helper's disclosure (`api/app/services/study_helper/disclosure.rb`), its privacy-page entry (`api/app/services/study_helper/privacy_entry.rb`) and the payload it builds (`api/app/services/study_helper/payload.rb`). `api/test/services/study_helper/whats_sent_test.rb` checks all four against `StudyHelper::WhatsSent`, so change them together.

Before sending or approving:

- [ ] Worrying-message alerts are delivered (p1.20, #690). Until then, the alert this notice promises isn't sent.
- [ ] The scheduled 90-day content and 12-month metadata purges run (p1.37, #707). Until then, expired conversation text is hidden, not deleted.

The privacy-page entry holds a `[[Confirm before approval: ...]]` placeholder for each of these, so it can't be approved until both are done.

Before sending, also replace `<parent or guardian name>`. The privacy page link works once the school approves the helper's privacy entry.

---

**Subject:** A new hint helper in your child's coding course

Hi <parent or guardian name>,

I'm writing to tell you about a new tool in your child's coding course at Code School of Guam.

Some exercises in our learning app, Hafa Class, now have a "Get a hint" panel. When your child gets stuck, they can ask it for help. It's an AI helper (Claude, from Anthropic). It gives one hint at a time, asks questions and helps them read error messages. It won't write their exercise code for them. The point is for them to work the problem out themselves, with a nudge when they need one. It can make mistakes, so they should check its hints against the lesson.

The helper is for learners 13 and older. Because your child is under 18, they can use it only after we've let you know, and this email is that notice.

**What's sent to the AI**

Each time your child sends the helper a message, Hafa Class sends Anthropic:

<!-- whats-sent:start -->
- Your child's message, and the recent messages in the same conversation (up to the last 6 exchanges).
- Any code and run output your child attaches or pastes.
- The course name, and the titles and goals of the lessons your child has reached.
- The lesson and exercise your child is on, including its "Stuck?" boxes and the staff answer, which your child doesn't see.
- Where your child is on the exercise and which hint step they're on, with a random reference in place of their name or account.
<!-- whats-sent:end -->

That's all. We don't send their email, account details, grades, submissions or anything from other learners. Before anything goes out, the app takes out passwords, email addresses, web links, and your child's own full name and username, where it spots them. It can miss things, so we ask learners not to type personal details.

**Who can read the conversations**

Your child's instructor and our school admins can read every helper conversation, and your child is told this before they start. You can ask to read your child's conversations too. Reply to this email and I'll set that up. If your child writes something that worries us, like about hurting themselves or someone else, the helper stops and I'm alerted right away.

**How long we keep them**

We keep the conversation text for up to 90 days, then delete it. We keep records of when and how the helper was used, without the text, for up to 12 months.

**If you'd rather your child not use it**

That's completely fine. The helper is optional. Reply to this email or tell your child's instructor, and we'll turn it off for your child.

The full details are on our privacy page: https://learn.codeschoolofguam.com/privacy#ai-disclosure-study_helper

If you have any questions, reply here and I'll get back to you.

Best,
Leon
