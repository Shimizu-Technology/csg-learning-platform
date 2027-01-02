# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :state, /\Acode\z/, :code_verifier, :audio, :raw_text, :suggested_text, :transcript, :package, :package_base64,
  :cohort_email_reply_to, :title_override, :attested_excerpt, :ai_grading_attribution,
  # Study helper learner text and model replies: a turn's message, and a
  # stored message's body and code card in SQL logs. Every other request's
  # top-level message and body are filtered with them.
  /\Amessage\z/, /\Abody\z/, :code_card,
  # The owner's weekly review note and candidate evaluation case turns can
  # quote a learner. Every request's top-level note and turns are filtered with it.
  /\Anote\z/, /\Aturns\z/,
  # Learner and author code and prose fields (submissions, code runners,
  # content blocks, author solutions, and uploaded file contents). Exact
  # matches keep identifiers such as content_block_id visible in logs.
  /\Atext\z/, /\Anotes\z/, /\Acontent\z/, /\Afiles\z/, /\Astdin\z/, /\Astarter_code\z/, /\Asolution\z/
]
