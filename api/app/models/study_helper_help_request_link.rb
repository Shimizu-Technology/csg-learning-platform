# A hint helper conversation linked to a help request by Ask Leon (design
# note section 12): one row per request and thread. The first Ask Leon on an
# exercise creates the request and its link; a later one from another
# conversation adds the learner's follow-up (help_request_reply) and a link
# for that conversation. Only StudyHelper::AskLeon writes links.
#
# The link outlives its conversation: purging the thread sets thread_id to
# null, and staff then see "Conversation expired". It goes with its request.
# client_request_id is the Ask Leon send that wrote it, so a retried send
# finds it instead of sending again.
class StudyHelperHelpRequestLink < ApplicationRecord
  belongs_to :school
  belongs_to :help_request
  belongs_to :thread, class_name: "StudyHelperThread", optional: true
  belongs_to :help_request_reply, optional: true
end
