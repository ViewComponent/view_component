# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "fileutils"
require "open3"
require "tmpdir"

class PerformanceTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)

  def test_measures_rendering_cold_digests_boot_and_executor
    Dir.mktmpdir do |directory|
      output = File.join(directory, "performance.json")
      stdout, stderr, status = Open3.capture3(
        {
          "VIEW_COMPONENT_LIB" => File.join(ROOT, "lib"),
          "PASSES" => "1",
          "SAMPLE_SECONDS" => "0.001",
          "BOOT_COMPONENTS" => "2"
        },
        RbConfig.ruby,
        File.join(ROOT, "performance/measure.rb"),
        output
      )
      assert(status.success?, "#{stdout}\n#{stderr}")

      results = JSON.parse(File.read(output))
      rails_version = Regexp.escape(Gem.loaded_specs.fetch("rails").version.to_s)
      assert_match(/\A#{rails_version}( \(\h{12}\))?\z/, results.dig("gems", "rails"))
      assert_equal(
        %w[
          component
          inline_call
          inline_erb_template
          slots
          collection
          cold_digest
          boot
          bootsnap_boot
          precompiled_boot
          executor
        ],
        results["scenarios"].keys
      )
      results["scenarios"].each_value do |scenario|
        assert_equal(1, scenario["ratios"].size)
        assert_equal(scenario["ratios"].first, scenario["ratio"])
        assert_equal([scenario["component_ms"]], scenario["component_times_ms"])
        %w[reference_ms component_ms reference_allocations component_allocations].each do |key|
          assert_operator(scenario[key], :>, 0)
        end
      end

      assert_operator(results.dig("scenarios", "boot", "total_boot_allocations"), :>, 0)
      assert_operator(results.dig("scenarios", "bootsnap_boot", "total_boot_allocations"), :>, 0)
      assert_operator(results.dig("scenarios", "precompiled_boot", "artifact_hits"), :>, 0)
      assert_operator(results.dig("scenarios", "precompiled_boot", "total_boot_allocations"), :>, 0)
    end
  end

  def test_comparison_reports_dependency_changes
    Dir.mktmpdir do |directory|
      results = lambda do |gems|
        {
          "rails" => "8.1",
          "ruby" => RUBY_DESCRIPTION,
          "gems" => gems,
          "scenarios" => {"component" => {"ratio" => 1.0, "ratios" => [1.0], "component_allocations" => 100}}
        }
      end

      base = File.join(directory, "base.json")
      head = File.join(directory, "head.json")
      File.write(base, JSON.generate(results.call("rails" => "8.1.0", "old" => "1.0", "view_component" => "4.0.0")))
      File.write(head, JSON.generate(results.call("rails" => "8.1.1", "new" => "2.0", "view_component" => "4.1.0")))

      stdout, stderr, status = Open3.capture3(RbConfig.ruby, File.join(ROOT, "performance/compare.rb"), base, head)

      assert(status.success?, "#{stdout}\n#{stderr}")
      assert_includes(stdout, "Dependency changes: `new` — → 2.0, `old` 1.0 → —, `rails` 8.1.0 → 8.1.1.")

      File.write(head, File.read(base))
      stdout, = Open3.capture3(RbConfig.ruby, File.join(ROOT, "performance/compare.rb"), base, head)
      assert_includes(stdout, "Dependencies are unchanged.")
    end
  end

  def test_comparison_rejects_absolute_time_regressions_with_unchanged_ratios
    Dir.mktmpdir do |directory|
      results = lambda do |times|
        {
          "rails" => "8.1",
          "ruby" => RUBY_DESCRIPTION,
          "scenarios" => {
            "component" => {
              "ratio" => 1.0,
              "ratios" => [1.0],
              "component_times_ms" => times,
              "component_allocations" => 100
            }
          }
        }
      end

      FileUtils.mkdir_p(File.join(directory, "base"))
      FileUtils.mkdir_p(File.join(directory, "head"))
      File.write(File.join(directory, "base/1.json"), JSON.generate(results.call([1.0, 9.0])))
      File.write(File.join(directory, "base/2.json"), JSON.generate(results.call([1.0])))
      File.write(File.join(directory, "head/1.json"), JSON.generate(results.call([1.2, 1.2, 1.0])))

      stdout, stderr, status = Open3.capture3(
        {"THRESHOLD" => "0.05", "TIME_THRESHOLD" => "0.1"},
        RbConfig.ruby,
        File.join(ROOT, "performance/compare.rb"),
        File.join(directory, "base"),
        File.join(directory, "head")
      )

      assert_equal(1, status.exitstatus, "#{stdout}\n#{stderr}")
      assert_includes(
        stdout,
        "| component | 1.000 | 1.000 | +0.0% | 1.000ms → 1.200ms | +20.0% | 100 → 100 | ❌ |"
      )
      assert_includes(stdout, "Time regressed by more than 10.0%: component.")
      refute_includes(stdout, "Ratio regressed")
    end
  end

  def test_comparison_rejects_cold_digest_boot_and_executor_regressions
    Dir.mktmpdir do |directory|
      base = File.join(directory, "base.json")
      head = File.join(directory, "head.json")
      results = {
        "rails" => "8.1",
        "ruby" => RUBY_DESCRIPTION,
        "scenarios" => %w[cold_digest boot executor].to_h do |name|
          [name, {"ratio" => 1.0, "ratios" => [1.0], "component_allocations" => 100}]
        end
      }
      File.write(base, JSON.generate(results))

      %w[cold_digest boot executor].each do |name|
        results["scenarios"].each do |scenario_name, scenario|
          scenario["ratio"] = (scenario_name == name) ? 2.0 : 1.0
          scenario["ratios"] = [scenario["ratio"]]
        end

        File.write(head, JSON.generate(results))

        stdout, stderr, status = Open3.capture3(
          {"THRESHOLD" => "0.05"},
          RbConfig.ruby,
          File.join(ROOT, "performance/compare.rb"),
          base,
          head
        )
        assert_equal(1, status.exitstatus, "#{stdout}\n#{stderr}")
        assert_includes(stdout, "Ratio regressed by more than 5.0%: #{name}.")
      end
    end
  end

  def test_comparison_reports_precompiled_boot_savings_against_bootsnap
    Dir.mktmpdir do |directory|
      base = File.join(directory, "base.json")
      head = File.join(directory, "head.json")
      scenario = lambda do |total_boot_ms, total_boot_allocations, artifact_hits = nil|
        result = {
          "ratio" => 1.0,
          "ratios" => [1.0],
          "component_ms" => 10.0,
          "component_times_ms" => [10.0],
          "component_allocations" => 100,
          "total_boot_times_ms" => [total_boot_ms],
          "total_boot_allocations" => total_boot_allocations
        }
        result["artifact_hits"] = artifact_hits if artifact_hits
        result
      end

      results = {
        "rails" => "8.1",
        "ruby" => RUBY_DESCRIPTION,
        "gems" => {},
        "scenarios" => {
          "bootsnap_boot" => scenario.call(1000, 10000),
          "precompiled_boot" => scenario.call(800, 5000, 6)
        }
      }
      File.write(base, JSON.generate(results))
      File.write(head, JSON.generate(results))

      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby,
        File.join(ROOT, "performance/compare.rb"),
        base,
        head
      )

      assert(status.success?, "#{stdout}\n#{stderr}")
      assert_includes(
        stdout,
        "Precompiled boot vs Bootsnap head boot: 1000.000ms → 800.000ms (-20.0%), allocations 10000 → 5000 (-50.0%), 6 artifact hits."
      )
    end
  end
end
