# frozen_string_literal: true

require "test_helper"
require "generators/view_component/erb/erb_generator"

Rails.application.load_generators

class ErbGeneratorTest < Rails::Generators::TestCase
  tests ViewComponent::Generators::ErbGenerator
  destination Dir.mktmpdir
  setup :prepare_destination

  arguments %w[user]

  def test_component_generator
    run_generator

    assert_file("app/components/user_component.html.erb") do |view|
      assert_match(/<div>Add User template here<\/div>/, view)
    end
  end

  def test_component_generator_with_sidecar
    run_generator(%w[user --sidecar])

    assert_file("app/components/user_component/user_component.html.erb") do |view|
      assert_match(/<div>Add User template here<\/div>/, view)
    end
  end

  def test_component_with_namespace
    run_generator(%w[admins/user])

    assert_file("app/components/admins/user_component.html.erb")
  end

  def test_component_with_namespace_and_sidecar
    run_generator(%w[admins/user --sidecar])

    assert_file("app/components/admins/user_component/user_component.html.erb")
  end

  def test_component_with_call
    run_generator(%w[user name --call])

    assert_no_file("app/components/user_component.html.erb")
  end

  def test_component_with_generate_sidecar
    with_generate_sidecar(true) do
      run_generator(%w[user])

      assert_file("app/components/user_component/user_component.html.erb") do |view|
        assert_match(/<div>Add User template here<\/div>/, view)
      end
    end
  end

  def test_no_sidecar_overrides_configuration
    with_generate_sidecar(true) { run_generator(%w[user --no-sidecar]) }

    assert_file("app/components/user_component.html.erb")
    assert_no_directory("app/components/user_component")
  end

  def test_no_stimulus_overrides_configuration
    with_generate_option(:stimulus_controller, true) { run_generator(%w[user --no-stimulus]) }

    assert_file("app/components/user_component.html.erb") do |template|
      refute_includes(template, "data-controller")
    end
  end
end
