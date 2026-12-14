# frozen_string_literal: true

require "bundler/setup"
require "minitest/autorun"
require "open3"
require "json"
require "tmpdir"
require "fileutils"

class BootsnapSandboxTest < Minitest::Test
  def test_build_and_boot
    with_sandbox do
      manifest = run_sandbox("build").lines.last.chomp
      assert_path_exists(manifest)

      warm = JSON.parse(run_sandbox("boot"))
      assert_operator(warm.fetch("hits"), :>, 0)
      assert_equal("Hello, World!", warm.fetch("rendered"))
      assert_equal("item", warm.fetch("collection"))
      assert_equal(File.join(@root, "app/components/greeting_component.html.erb"), warm.fetch("location").first)

      artifact = Dir[File.join(File.dirname(manifest), "**/*.rb")].fetch(0)
      File.write(artifact, "raise 'stale generated method'")
      modified = JSON.parse(run_sandbox("boot"))
      assert_equal("Hello, World!", modified.fetch("rendered"))
      assert_equal(0, modified.fetch("hits"))

      run_sandbox("build")
      write("app/components/greeting_component.yml", "en:\n  hello: Goodbye\n")
      stale = JSON.parse(run_sandbox("boot"))
      assert_equal("Goodbye, World!", stale.fetch("rendered"))
      assert_equal(0, stale.fetch("hits"))

      File.delete(manifest)
      fallback = JSON.parse(run_sandbox("boot"))
      assert_equal("Goodbye, World!", fallback.fetch("rendered"))
      assert_equal(0, fallback.fetch("hits"))
      refute_equal(warm.fetch("digest"), fallback.fetch("digest"))
      assert_equal(warm.fetch("location"), fallback.fetch("location"))
      refute_path_exists(manifest)
    end
  end

  def test_build_after_environment_was_already_loaded
    with_sandbox do
      manifest = run_sandbox("build_after_environment").lines.last.chomp
      assert_path_exists(manifest)
      assert_equal("loaded", File.read(File.join(@root, "component_loaded")))
      assert_operator(JSON.parse(run_sandbox("boot")).fetch("hits"), :>, 0)
    end
  end

  private

  def with_sandbox
    Dir.mktmpdir("view-component-bootsnap") do |directory|
      @root = File.realpath(directory)
      write("config/environment.rb", "BootsnapSandbox.initialize!\n")
      write("app/components/application_component.rb", "class ApplicationComponent < ViewComponent::Base; end\n")
      write(
        "app/components/greeting_component.rb",
        <<~RUBY
          File.write(ENV.fetch("COMPONENT_LOAD_MARKER"), "loaded")

          class GreetingComponent < ApplicationComponent
            with_collection_parameter :item
            renders_one :heading

            def initialize(item:)
              @item = item
            end

            def default_heading = @item
          end
        RUBY
      )
      write("app/components/greeting_component.html.erb", "<%= t(\".hello\") %>, <%= heading %>!")
      write("app/components/greeting_component.yml", "en:\n  hello: Hello\n")

      yield
    end
  end

  def write(path, source)
    path = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, source)
  end

  def run_sandbox(mode)
    gemfile = Bundler.default_gemfile.to_s
    output, errors, status = Bundler.with_unbundled_env do
      Open3.capture3(
        {
          "BUNDLE_GEMFILE" => gemfile,
          "RAILS_ENV" => "production",
          "COMPONENT_LOAD_MARKER" => File.join(@root, "component_loaded"),
          "BOOTSNAP_CACHE_DIR" => File.join(@root, "cache")
        },
        RbConfig.ruby,
        "-I",
        File.expand_path("../../lib", __dir__),
        File.join(__dir__, "boot.rb"),
        mode,
        chdir: @root
      )
    end

    assert(status.success?, "#{mode} failed:\n#{output}#{errors}")
    output
  end
end
