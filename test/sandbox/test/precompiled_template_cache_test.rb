# frozen_string_literal: true

require "test_helper"
require "view_component/precompiled_template_cache"
require "coverage"
require "tempfile"

class PrecompiledTemplateCacheTest < ViewComponent::TestCase
  def test_precompiled_artifacts_are_valid_ruby
    component = CurrentTemplateComponent
    component.__vc_compile
    expected_output = render_inline(component.new).to_html

    component.__vc_compiler.precompiled_artifacts.each do |_, source|
      generated_source = "class ::#{component.name}\n#{source}\nend"

      if defined?(RubyVM::InstructionSequence)
        assert_silent { RubyVM::InstructionSequence.compile(generated_source) }
      end

      Tempfile.create(["precompiled-template-", ".rb"]) do |file|
        file.write(generated_source)
        file.flush
        load(file.path)
      end
    end

    assert_equal(expected_output, render_inline(component.new).to_html)
  ensure
    component&.__vc_compile(force: true)
  end

  def test_fingerprint_changes_when_template_source_changes
    component = CurrentTemplateComponent
    component.__vc_compile
    compiler = component.__vc_compiler
    initial_fingerprint = ViewComponent::PrecompiledTemplateCache.fingerprint(component, compiler.send(:templates))
    templates = compiler.send(:templates)
    template_index = templates.index { |item| item.type == :file }
    template = templates[template_index].dup
    original_source = template.source

    template.define_singleton_method(:source) { "#{original_source} " }
    changed_templates = templates.dup
    changed_templates[template_index] = template

    refute_equal(
      initial_fingerprint,
      ViewComponent::PrecompiledTemplateCache.fingerprint(component, changed_templates)
    )
  end

  def test_precompiled_artifacts_support_multiple_templates
    component = VariantTemplateAndInlineVariantTemplateComponent
    component.__vc_compile

    component.__vc_compiler.precompiled_artifacts.each do |_, source|
      generated_source = "class ::#{component.name}\n#{source}\nend"

      if defined?(RubyVM::InstructionSequence)
        assert_silent { RubyVM::InstructionSequence.compile(generated_source) }
      end
    end
  end

  def test_precompiled_artifacts_preserve_template_source_locations
    return unless defined?(RubyVM::InstructionSequence)

    component = CurrentTemplateComponent
    component.__vc_compile
    compiler = component.__vc_compiler
    template = compiler.send(:templates).find { |item| item.type == :file }
    expected_location = component.instance_method(template.call_method_name).source_location
    source_path, source, source_line = compiler.precompiled_artifacts.first
    generated_source = "class ::#{component.name}\n#{source}\nend"

    RubyVM::InstructionSequence.compile(generated_source, source_path, source_path, source_line).eval

    assert_equal(expected_location, component.instance_method(template.call_method_name).source_location)
  ensure
    component&.__vc_compile(force: true)
  end

  def test_stale_fingerprint_falls_back_to_normal_compilation
    component = CurrentTemplateComponent
    component.__vc_compile
    compiler = component.__vc_compiler
    cache = ViewComponent::PrecompiledTemplateCache
    state = cache.send(:state)
    previous_manifest = state[:manifest]
    state[:manifest] = {
      "components" => {
        component.name => {
          "fingerprint" => "stale",
          "artifacts" => []
        }
      }
    }

    cache.stub(:runtime_enabled?, true) do
      cache.stub(:bootsnap_supported?, true) do
        refute(cache.load(component, compiler.send(:templates)))
      end
    end

  ensure
    state[:manifest] = previous_manifest if state
  end

  def test_runtime_cache_is_limited_to_production_with_eager_loading_and_class_caching
    view_config = Struct.new(:precompiled_templates_dir).new("tmp/view_component")
    config = Struct.new(:eager_load, :cache_classes, :view_component).new(true, true, view_config)
    app = Struct.new(:config).new(config)

    Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("production")) do
      assert(ViewComponent::PrecompiledTemplateCache.runtime_enabled?(app))

      config.eager_load = false
      refute(ViewComponent::PrecompiledTemplateCache.runtime_enabled?(app))

      config.eager_load = true
      config.cache_classes = false
      refute(ViewComponent::PrecompiledTemplateCache.runtime_enabled?(app))

      config.cache_classes = true
      Coverage.stub(:running?, true) do
        refute(ViewComponent::PrecompiledTemplateCache.runtime_enabled?(app))
      end
    end
  end
end
