# frozen_string_literal: true

require "test_helper"
require "generators/view_component/stimulus/stimulus_generator"

Rails.application.load_generators

class StimulusGeneratorTest < Rails::Generators::TestCase
  tests ViewComponent::Generators::StimulusGenerator
  destination Dir.mktmpdir
  setup :prepare_destination

  arguments %w[user]

  def test_component_generator
    run_generator

    assert_file("app/components/user_component_controller.js") do |view|
      assert_match(/Hello, Stimulus!/, view)
    end
  end

  def test_component_generator_with_sidecar
    run_generator(%w[user --sidecar])

    assert_file("app/components/user_component/user_component_controller.js") do |view|
      assert_match(/Hello, Stimulus!/, view)
    end
  end

  def test_component_with_namespace
    run_generator(%w[admins/user])

    assert_file("app/components/admins/user_component_controller.js")
  end

  def test_component_with_namespace_and_sidecar
    run_generator(%w[admins/user --sidecar])

    assert_file("app/components/admins/user_component/user_component_controller.js")
  end

  def test_component_with_generate_sidecar
    with_generate_sidecar(true) do
      run_generator(%w[user])

      assert_file("app/components/user_component/user_component_controller.js")
    end
  end

  def test_no_typescript_overrides_configuration
    with_generate_option(:typescript, true) { run_generator(%w[user --no-typescript]) }

    assert_file("app/components/user_component_controller.js")
    assert_no_file("app/components/user_component_controller.ts")
  end

  def test_typescript_configuration_applies_when_the_option_is_omitted
    with_generate_option(:typescript, true) { run_generator(%w[user]) }

    assert_file("app/components/user_component_controller.ts")
    assert_no_file("app/components/user_component_controller.js")
  end
end
