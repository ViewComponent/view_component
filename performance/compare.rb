#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares performance/measure.rb runs and fails when any scenario's
# render, cold digest, boot, or development executor ratio regresses by
# more than THRESHOLD (default 0.05), or its absolute component time regresses
# by more than TIME_THRESHOLD (default 0.10). Ratios cancel out machine noise,
# while absolute times catch dependency changes that slow components and
# partials alike.
#
#   ruby performance/compare.rb base.json head.json
#   ruby performance/compare.rb base/ head/
#
# Given directories, it pools the passes from every JSON file in each, since
# timings vary more between processes than between passes in one process.

require "json"

abort("Usage: ruby performance/compare.rb BASE HEAD") unless ARGV.size == 2

median = -> (values) { values.sort[values.size / 2] }
base, head = ARGV.map do |path|
  runs = (File.directory?(path) ? Dir[File.join(path, "*.json")].sort : [path]).map { |file|
    JSON.parse(File.read(file))
  }
  abort("No runs found in #{path}") if runs.empty?

  runs.first.merge(
    "scenarios" => runs.first["scenarios"].to_h do |name, scenario|
      ratios = runs.flat_map { |run| run.dig("scenarios", name, "ratios") || [] }
      times = runs.flat_map { |run| run.dig("scenarios", name, "component_times_ms") || [] }
      scenario = scenario.merge("ratio" => median.call(ratios), "ratios" => ratios)
      scenario = scenario.merge("component_ms" => median.call(times), "component_times_ms" => times) if times.any?
      [name, scenario]
    end
  )
end

threshold = Float(ENV.fetch("THRESHOLD", 0.05))
time_threshold = Float(ENV.fetch("TIME_THRESHOLD", 0.10))
percent = -> (value) { "#{(value * 100).round(1)}%" }

puts("### ViewComponent performance (Rails #{head["rails"]}, #{head["ruby"].split.first(2).join(" ")})")
puts
puts(
  "Ratios are component render time / equivalent partial render time; for `cold_digest`, cold component digest time / cold partial digest time; for `boot`, time spent in ViewComponent during boot / the rest of boot; and for `executor`, development executor time with ViewComponent / Rails alone. Lower is faster. Times are median absolute component times, measured on the same runner."
)
puts
base_gems = base.fetch("gems", {}).except("view_component")
head_gems = head.fetch("gems", {}).except("view_component")
dependency_changes = (base_gems.keys | head_gems.keys).sort.filter_map do |name|
  next if base_gems[name] == head_gems[name]

  "`#{name}` #{base_gems[name] || "—"} → #{head_gems[name] || "—"}"
end

if dependency_changes.empty?
  puts("Dependencies are unchanged.")
else
  puts("Dependency changes: #{dependency_changes.join(", ")}.")
end

puts
puts("| Scenario | Base ratio | Head ratio | Change | Time (base → head) | Change | Allocations (base → head) | |")
puts("| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |")

ratio_regressions = []
time_regressions = []
head["scenarios"].each do |name, current|
  previous = base["scenarios"][name]
  unless previous
    puts(
      "| #{name} | — | #{format("%.3f", current["ratio"])} | new | — | | #{current["component_allocations"]} | |"
    )
    next
  end

  change = current["ratio"] / previous["ratio"] - 1
  ratio_regressions << name if change > threshold

  time = "—"
  time_change = ""
  if previous["component_ms"] && current["component_ms"]
    time = format("%.3fms → %.3fms", previous["component_ms"], current["component_ms"])
    time_change = current["component_ms"] / previous["component_ms"] - 1
    time_regressions << name if time_change > time_threshold
    time_change = format("%+.1f%%", time_change * 100)
  end

  puts(
    format(
      "| %s | %.3f | %.3f | %+.1f%% | %s | %s | %d → %d | %s |",
      name,
      previous["ratio"],
      current["ratio"],
      change * 100,
      time,
      time_change,
      previous["component_allocations"],
      current["component_allocations"],
      (ratio_regressions.include?(name) || time_regressions.include?(name)) ? "❌" : "✅"
    )
  )
end

puts
if ratio_regressions.empty? && time_regressions.empty?
  puts(
    "No ratio regressed by more than #{percent.call(threshold)} and no time by more than #{percent.call(time_threshold)}."
  )
else
  if ratio_regressions.any?
    puts("Ratio regressed by more than #{percent.call(threshold)}: #{ratio_regressions.join(", ")}.")
  end

  if time_regressions.any?
    puts("Time regressed by more than #{percent.call(time_threshold)}: #{time_regressions.join(", ")}.")
  end

  exit(1)
end
