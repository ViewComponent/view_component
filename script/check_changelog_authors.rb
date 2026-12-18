# frozen_string_literal: true

changelog_path = ARGV.fetch(0) { File.expand_path("../docs/CHANGELOG.md", __dir__) }
changelog = File.read(changelog_path)
main_heading = changelog.match(/^## main[ \t]*\r?\n/)

abort("Could not find the ## main section in docs/CHANGELOG.md") unless main_heading

section_start = main_heading.end(0)
section_end = changelog.index(/^## /, section_start) || changelog.length
main_section = changelog[section_start...section_end]
first_section_line = changelog[0...section_start].count("\n") + 1
lines = main_section.lines
entry_indexes = lines.each_index.select { |index| lines[index].start_with?("* ") }
missing_authors = entry_indexes.reject do |index|
  entry_end = entry_indexes.find { |next_index| next_index > index } || lines.length
  author_line = lines[(index + 1)...entry_end].find { |line| !line.strip.empty? }
  author_line&.match?(/^    \*[^*\r\n]+\*[ \t]*\r?$/)
end

unless missing_authors.empty?
  missing_authors.each do |index|
    warn("docs/CHANGELOG.md:#{first_section_line + index}: add an indented italic author below this entry")
  end

  exit(1)
end

puts("All #{entry_indexes.length} changelog entries under ## main have an indented author.")
