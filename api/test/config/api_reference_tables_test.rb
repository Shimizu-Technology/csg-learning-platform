require "test_helper"

# A pipe inside a table cell must be escaped (\|), or Markdown splits the row
# and the rest of its description is lost.
class ApiReferenceTablesTest < ActiveSupport::TestCase
  test "every API reference table row has as many cells as its header" do
    rows = []
    header = nil
    fenced = false
    Rails.root.join("../docs/API_REFERENCE.md").read.each_line.with_index(1) do |line, number|
      fenced = !fenced if line.start_with?("```")
      next header = nil if fenced || !line.start_with?("|")

      cells = line.strip.delete_prefix("|").delete_suffix("|").split(/(?<!\\)\|/, -1).size
      header ||= cells
      rows << number if cells != header
    end

    assert_empty rows, "rows with an unescaped pipe in a cell (line numbers)"
  end
end
