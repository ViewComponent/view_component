# frozen_string_literal: true

require "test_helper"
require "generators/view_component/component/component_generator"

Rails.application.load_generators

class ComponentGeneratorTest < Rails::Generators::TestCase
  tests ViewComponent::Generators::ComponentGenerator
  destination Dir.mktmpdir
  setup :prepare_destination

  arguments %w[user]

  def test_component
    run_generator

    assert_file("app/components/user_component.rb") do |component|
      assert_no_match(/module/, component)
      assert_match(/class UserComponent < ViewComponent::Base/, component)
      assert_no_match(/def initialize/, component)
    end
  end

  def test_component_tests
    run_generator(%w[user --test-framework test_unit])

    assert_file("test/components/user_component_test.rb") do |component|
      assert_no_match(/module/, component)
      assert_match(/class UserComponentTest < /, component)
      assert_match(/def test_component_renders_something_useful/, component)
    end
  end

  def test_component_without_suffix_renders
    run_generator(%w[unsuffixed_card --skip-suffix])

    assert_file("app/components/unsuffixed_card.html.erb")
    assert_no_file("app/components/unsuffixed_card_component.html.erb")
    load(File.join(destination_root, "app/components/unsuffixed_card.rb"))

    assert_includes(ActionController::Base.render(UnsuffixedCard.new), "Add UnsuffixedCard template here")
  ensure
    Object.send(:remove_const, :UnsuffixedCard) if Object.const_defined?(:UnsuffixedCard, false)
  end

  def test_skip_suffix_applies_to_sidecars_previews_and_tests
    with_preview_paths([]) do
      run_generator(
        %w[unsuffixed_card --skip-suffix --sidecar --locale --stimulus --preview --test-framework test_unit]
      )

      assert_file("app/components/unsuffixed_card/unsuffixed_card.html.erb") do |template|
        assert_includes(template, "data-controller=\"unsuffixed-card--unsuffixed-card\"")
      end

      assert_file("app/components/unsuffixed_card/unsuffixed_card_controller.js")
      assert_file("app/components/unsuffixed_card/unsuffixed_card.yml")
      assert_file("test/components/unsuffixed_card_test.rb") do |test|
        assert_includes(test, "class UnsuffixedCardTest")
        assert_includes(test, "render_inline(UnsuffixedCard.new")
      end

      assert_file("test/components/previews/unsuffixed_card_preview.rb") do |preview|
        assert_includes(preview, "class UnsuffixedCardPreview")
        assert_includes(preview, "render(UnsuffixedCard.new)")
      end

      load(File.join(destination_root, "app/components/unsuffixed_card.rb"))
      assert_includes(ActionController::Base.render(UnsuffixedCard.new), "Add UnsuffixedCard template here")
    end

  ensure
    Object.send(:remove_const, :UnsuffixedCard) if Object.const_defined?(:UnsuffixedCard, false)
  end

  def test_skip_suffix_applies_to_namespaced_rspec_components
    run_generator(%w[admin/card --skip-suffix --test-framework rspec])

    assert_file("app/components/admin/card.rb") do |component|
      assert_includes(component, "class Admin::Card <")
    end

    assert_file("app/components/admin/card.html.erb")
    assert_file("spec/components/admin/card_spec.rb") do |spec|
      assert_includes(spec, "RSpec.describe Admin::Card,")
    end
  end

  def test_skip_suffix_checks_the_unsuffixed_class_for_collisions
    assert_raises(Rails::Generators::Error) do
      generator = ViewComponent::Generators::ComponentGenerator.new(
        ["ViewComponent::Base"],
        ["--skip-suffix"],
        destination_root: destination_root
      )
      generator.check_class_collision
    end
  end

  def test_component_preview
    with_preview_paths([]) do
      run_generator(%w[user --preview])

      assert_file("test/components/previews/user_component_preview.rb") do |component|
        assert_no_match(/module/, component)
        assert_match(/class UserComponentPreview < /, component)
        assert_match(/render\(UserComponent.new\)/, component)
      end
    end
  end

  def test_component_with_arguments
    run_generator(%w[user name])

    assert_file("app/components/user_component.rb") do |component|
      assert_no_match(/module/, component)
      assert_match(/class UserComponent < /, component)
      assert_match(/def initialize\(name:\)/, component)
    end
  end

  def test_component_with_call
    run_generator(%w[user name --call])

    assert_file("app/components/user_component.rb") do |component|
      assert_match(/def call/, component)
    end

    assert_no_file("app/components/user_component.html.erb")
    assert_no_file("component.html.erb")
  end

  def test_component_with_inline
    run_generator(%w[user name --inline])

    assert_file("app/components/user_component.rb") do |component|
      assert_match(/erb_template/, component)
    end

    assert_no_file("app/components/user_component.html.erb")
    assert_no_file("component.html.erb")
  end

  def test_component_with_parent
    run_generator(%w[user --parent MyOtherBaseComponent])

    assert_file("app/components/user_component.rb") do |component|
      assert_no_match(/module/, component)
      assert_match(/class UserComponent < MyOtherBaseComponent/, component)
    end
  end

  def test_component_with_parent_and_application_component_class
    with_application_component_class do
      run_generator(%w[user --parent MyOtherBaseComponent])

      assert_file("app/components/user_component.rb") do |component|
        assert_no_match(/module/, component)
        assert_match(/class UserComponent < MyOtherBaseComponent/, component)
      end
    end
  end

  def test_component_with_parent_and_custom_parent_class
    with_custom_parent_class("MyBaseComponent") do
      run_generator(%w[user --parent MyOtherBaseComponent])

      assert_file("app/components/user_component.rb") do |component|
        assert_no_match(/module/, component)
        assert_match(/class UserComponent < MyOtherBaseComponent/, component)
      end
    end
  end

  def test_component_with_namespace
    run_generator(%w[admins/user])

    assert_file("app/components/admins/user_component.rb") do |component|
      assert_no_match(/module/, component)
      assert_match(/class Admins::UserComponent < /, component)
    end
  end

  def test_component_tests_with_namespace
    run_generator(%w[admins/user --test-framework test_unit])

    assert_file("test/components/admins/user_component_test.rb") do |component|
      assert_no_match(/module/, component)
      assert_match(/class Admins::UserComponentTest < /, component)
      assert_match(/def test_component_renders_something_useful/, component)
    end
  end

  def test_invoking_erb_template_engine
    run_generator(%w[user --template-engine erb])

    assert_file("app/components/user_component.html.erb")
  end

  def test_invoking_slim_template_engine
    run_generator(%w[user --template-engine slim])

    assert_file("app/components/user_component.html.slim")
  end

  def test_invoking_slim_template_engine_inline
    run_generator(%w[user --inline --template-engine slim])

    assert_file("app/components/user_component.rb") do |component|
      assert_match(/slim_template <<~SLIM/, component)
    end

    assert_no_file("app/components/user_component.html.slim")
    assert_no_file("component.html.erb")
  end

  def test_invoking_haml_template_engine
    run_generator(%w[user --template-engine haml])

    assert_file("app/components/user_component.html.haml")
  end

  def test_invoking_tailwindcss_template_engine
    run_generator(%w[user --template-engine tailwindcss])

    assert_file("app/components/user_component.html.erb")
  end

  def test_generating_components_with_custom_component_path
    with_custom_component_path("app/parts") do
      run_generator(%w[user])

      assert_file("app/parts/user_component.rb")
      assert_file("app/parts/user_component.html.erb")
    end
  end

  def test_generating_components_with_application_component_class
    with_application_component_class do
      run_generator(%w[user])

      assert_file("app/components/user_component.rb") do |component|
        assert_no_match(/module/, component)
        assert_match(/class UserComponent < ApplicationComponent/, component)
      end
    end
  end

  def test_generating_components_with_custom_parent_class
    with_custom_parent_class("MyBaseComponent") do
      run_generator(%w[user])

      assert_file("app/components/user_component.rb") do |component|
        assert_no_match(/module/, component)
        assert_match(/class UserComponent < MyBaseComponent/, component)
      end
    end
  end

  def test_generating_components_with_application_component_class_and_custom_parent_class
    with_application_component_class do
      with_custom_parent_class("MyBaseComponent") do
        run_generator(%w[user])

        assert_file("app/components/user_component.rb") do |component|
          assert_no_match(/module/, component)
          assert_match(/class UserComponent < MyBaseComponent/, component)
        end
      end
    end
  end

  def test_component_with_stimulus
    run_generator(%w[user --stimulus])

    assert_file("app/components/user_component.html.erb") do |component|
      assert_match(/data-controller="user-component"/, component)
    end

    assert_file("app/components/user_component_controller.js")
  end

  def test_component_with_stimulus_and_inline
    run_generator(%w[user --stimulus --call])

    assert_file("app/components/user_component.rb") do |component|
      assert_match(/data: { controller: "user-component" }/, component)
    end

    assert_file("app/components/user_component_controller.js")
  end

  def test_component_with_legacy_stimulus_and_sidecar
    with_package_json({dependencies: {stimulus: "0.0.0"}}) do
      run_generator(%w[user --stimulus --sidecar])

      assert_file("app/components/user_component/user_component_controller.js") do |file|
        assert_match(/import { Controller } from "stimulus"/, file)
      end
    end
  end

  def test_component_with_stimulus_and_sidecar
    run_generator(%w[user --stimulus --sidecar])

    assert_file("app/components/user_component/user_component_controller.js") do |file|
      assert_match(/import { Controller } from "@hotwired\/stimulus"/, file)
    end
  end

  def test_component_with_stimulus_and_sidecar_and_inline
    run_generator(%w[user --stimulus --sidecar --call])

    assert_file("app/components/user_component.rb") do |component|
      assert_match(/data: { controller: "user-component--user-component" }/, component)
    end

    assert_file("app/components/user_component/user_component_controller.js")
  end

  def test_component_with_locale
    run_generator(%w[user --locale])

    assert_file("app/components/user_component.rb")
    assert_file("app/components/user_component.yml")
  end

  def test_component_with_locale_and_sidecar
    run_generator(%w[user --locale --sidecar])

    assert_file("app/components/user_component.rb")
    assert_file("app/components/user_component/user_component.yml")
  end

  def test_component_with_generate_sidecar
    with_generate_sidecar(true) do
      run_generator(%w[user])

      assert_file("app/components/user_component/user_component.html.erb")
    end
  end

  def test_no_sidecar_overrides_configuration_for_all_generated_files
    with_generate_sidecar(true) do
      run_generator(%w[user --no-sidecar --locale --stimulus])
    end

    assert_file("app/components/user_component.html.erb")
    assert_file("app/components/user_component.yml")
    assert_file("app/components/user_component_controller.js")
    assert_no_directory("app/components/user_component")
  end

  def test_no_stimulus_overrides_configuration_in_templates
    with_generate_option(:stimulus_controller, true) do
      run_generator(%w[user --no-stimulus])
    end

    assert_file("app/components/user_component.html.erb") do |template|
      refute_includes(template, "data-controller")
    end

    assert_no_file("app/components/user_component_controller.js")
  end

  def test_stimulus_configuration_applies_to_the_template_and_controller
    with_generate_option(:stimulus_controller, true) do
      run_generator(%w[user])
    end

    assert_file("app/components/user_component.html.erb") do |template|
      assert_includes(template, "data-controller=\"user-component\"")
    end

    assert_file("app/components/user_component_controller.js")
  end

  def test_no_typescript_overrides_configuration_in_the_stimulus_hook
    with_generate_option(:typescript, true) do
      run_generator(%w[user --stimulus --no-typescript])
    end

    assert_file("app/components/user_component_controller.js")
    assert_no_file("app/components/user_component_controller.ts")
  end

  def test_typescript_option_is_forwarded_to_the_stimulus_hook
    run_generator(%w[user --stimulus --typescript])

    assert_file("app/components/user_component_controller.ts")
    assert_no_file("app/components/user_component_controller.js")
  end

  private

  def with_package_json(content, &block)
    package_json_pathname = Rails.root.join("package.json")
    package_json_pathname.write(JSON.generate(content))
    yield
  ensure
    package_json_pathname.delete
  end
end
