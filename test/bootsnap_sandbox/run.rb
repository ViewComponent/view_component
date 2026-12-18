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

      [
        File.join(@root, "app/components/greeting_component.html.erb"),
        File.join(@root, "app/components/greeting_component.yml")
      ].each do |path|
        File.utime(Time.at(0), Time.at(0), path)
      end

      warm = JSON.parse(run_sandbox("boot"))
      assert_operator(warm.fetch("hits"), :>, 0)
      assert_equal("Hello, World!", warm.fetch("rendered"))
      assert_equal("Email World", warm.fetch("email_call"))
      assert_equal("item", warm.fetch("collection"))
      assert_equal(File.join(@root, "app/components/greeting_component.html.erb"), warm.fetch("location").first)

      recompiled = JSON.parse(run_sandbox("boot_recompile"))
      assert_equal(warm.fetch("location"), recompiled.fetch("location"))
      assert_equal("Hello, World!", recompiled.fetch("rendered"))
      assert_equal("Email World", recompiled.fetch("email_call"))
      assert_operator(recompiled.fetch("hits"), :>, warm.fetch("hits"))

      directory = File.dirname(manifest)
      artifact = Dir[File.join(directory, "*.rb")].fetch(0)
      File.delete(artifact)
      missing_artifact = JSON.parse(run_sandbox("boot"))
      assert_equal("Hello, World!", missing_artifact.fetch("rendered"))
      assert_equal(0, missing_artifact.fetch("hits"))

      run_sandbox("build")
      assert_path_exists(artifact)

      File.delete(manifest)
      fallback = JSON.parse(run_sandbox("boot"))
      assert_equal("Hello, World!", fallback.fetch("rendered"))
      assert_equal(0, fallback.fetch("hits"))
      assert_equal(warm.fetch("digest"), fallback.fetch("digest"))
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

            def call_email = "Email \#{@item}"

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
    output, errors, status = Open3.capture3(
      {
        "RAILS_ENV" => "production",
        "COMPONENT_LOAD_MARKER" => File.join(@root, "component_loaded"),
        "BOOTSNAP_CACHE_DIR" => File.join(@root, "cache")
      },
      RbConfig.ruby,
      File.join(__dir__, "boot.rb"),
      mode,
      chdir: @root
    )

    assert(status.success?, "#{mode} failed:\n#{output}#{errors}")
    output
  end
end
