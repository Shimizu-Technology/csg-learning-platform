require "test_helper"

# A pipe inside a table cell must be escaped (\|), or Markdown splits the row
# and the rest of its description is lost. A table is found as GFM finds it:
# a header row, then a delimiter row with as many cells, with or without the
# outer pipes. It runs to the first blank line.
class ApiReferenceTablesTest < ActiveSupport::TestCase
  PIPE = /(?<!\\)\|/
  DELIMITER_CELL = /\A\s*:?-+:?\s*\z/

  test "every API reference table row has as many cells as its header" do
    assert_empty bad_rows(Rails.root.join("../docs/API_REFERENCE.md").read), "rows with an unescaped pipe in a cell (line numbers)"
  end

  test "rows are checked with or without the outer pipes, and never inside a fenced example" do
    text = <<~MARKDOWN
      Method | Description
      --- | ---
      GET | One part
      GET | First part | Second part

      | Method | Description |
      |--------|-------------|
      | `GET` | Reads \\| writes |
      | `POST` | Saves | and more |

      ```
      | a | b |
      |---|---|
      | 1 | 2 | 3 |
      ```

      Not | a table
    MARKDOWN

    assert_equal [ 4, 9 ], bad_rows(text)
  end

  private

  # The line numbers of table rows whose cell count differs from the header's.
  def bad_rows(text)
    lines = text.lines
    rows = []
    header = nil
    fenced = false
    lines.each_with_index do |line, index|
      if line.start_with?("```")
        fenced = !fenced
        header = nil
        next
      end
      next header = nil if fenced || line.strip.empty?

      if header
        rows << index + 1 if cells(line).size != header
      elsif index.positive? && delimiter?(line, lines[index - 1])
        header = cells(lines[index - 1]).size
      end
    end
    rows
  end

  def delimiter?(line, previous)
    return false unless line.match?(PIPE) || previous.match?(PIPE)

    delimiter = cells(line)
    delimiter.all? { |cell| cell.match?(DELIMITER_CELL) } && delimiter.size == cells(previous).size
  end

  def cells(line)
    line.strip.delete_prefix("|").sub(/#{PIPE}\z/o, "").split(PIPE, -1)
  end
end
