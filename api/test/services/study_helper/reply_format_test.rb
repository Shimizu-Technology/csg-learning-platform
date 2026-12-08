require "test_helper"

# The structure every helper reply comes back in: one JSON object with
# exactly reply, worrying and answer_request. Anything else is malformed.
class StudyHelper::ReplyFormatTest < ActiveSupport::TestCase
  REPLY = "What does `total` hold before the loop starts?".freeze

  test "a structured reply gives its text and both flags" do
    parsed = parse(reply: REPLY, worrying: false, answer_request: true)
    assert_equal REPLY, parsed.reply
    assert_equal({ "worrying" => false, "answer_request" => true }, parsed.flags)

    assert parse(reply: REPLY, worrying: true, answer_request: false).worrying
    assert_equal REPLY, StudyHelper::ReplyFormat.parse("\n  #{{ answer_request: false, worrying: false, reply: REPLY }.to_json}\n").reply,
      "key order and surrounding whitespace don't matter"
  end

  test "anything without the structure is malformed" do
    whole = { reply: REPLY, worrying: false, answer_request: false }
    [
      nil, "", "   ", REPLY, "null", "true", "[]", "\"#{REPLY}\"", whole.to_json[0..-2],
      "```json\n#{whole.to_json}\n```", "#{whole.to_json} Hope that helps!", "Sure: #{whole.to_json}", [ whole, whole ].to_json,
      whole.except(:worrying).to_json, whole.except(:answer_request).to_json, whole.except(:reply).to_json, whole.merge(hint: "x").to_json,
      whole.merge(reply: "").to_json, whole.merge(reply: " \n ").to_json, whole.merge(reply: nil).to_json, whole.merge(reply: [ REPLY ]).to_json,
      whole.merge(reply: { text: REPLY }).to_json, whole.merge(worrying: "false").to_json, whole.merge(worrying: 0).to_json,
      whole.merge(worrying: nil).to_json, whole.merge(answer_request: "yes").to_json, "{\"reply\": \"#{REPLY}\", \"worrying\": false, \"answer_request\": False}",
      "#{'[' * 200}#{']' * 200}", "{\"reply\": \"\xFF\", \"worrying\": false, \"answer_request\": false}".dup.force_encoding("UTF-8")
    ].each do |text|
      assert_nil StudyHelper::ReplyFormat.parse(text), text.inspect
    end
  end

  private

  def parse(value) = StudyHelper::ReplyFormat.parse(value.to_json)

  test "a reply flagged worrying may be blank, and one that isn't flagged may not" do
    [ "", "   ", "\n\t" ].each do |blank|
      parsed = StudyHelper::ReplyFormat.parse(JSON.generate(reply: blank, worrying: true, answer_request: false))
      assert parsed&.worrying, blank.inspect
      assert_nil StudyHelper::ReplyFormat.parse(JSON.generate(reply: blank, worrying: false, answer_request: false)), blank.inspect
    end
    assert_nil StudyHelper::ReplyFormat.parse(JSON.generate(reply: nil, worrying: true, answer_request: false)), "the reply is still text"
    assert_nil StudyHelper::ReplyFormat.parse(JSON.generate(reply: "", worrying: "yes", answer_request: false)), "the flag is still a boolean"
  end
end
