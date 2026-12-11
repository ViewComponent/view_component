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

  def test_load_generates_templates_on_a_cache_miss_and_reuses_them_on_a_hit
    component = CurrentTemplateComponent
    component.__vc_compile
    compiler = component.__vc_compiler
    expected_output = render_inline(component.new).to_html
    cache = ViewComponent::PrecompiledTemplateCache
    templates = compiler.send(:templates)

    Dir.mktmpdir do |path|
      directory = Pathname.new(path).realpath
      cache.stub(:artifact_directory, directory) do
        cache.stub(:runtime_enabled?, true) do
          cache.stub(:install_bootsnap_path_remapping, nil) do
            assert(cache.load(component, templates))
            artifacts = directory.glob("**/*.rb")
            assert_equal(templates.length + 1, artifacts.length)
            assert_equal(expected_output, render_inline(component.new).to_html)

            compiler.stub(:precompiled_artifacts, -> { flunk("regenerated cached templates") }) do
              assert(cache.load(component, templates))
            end

            File.delete(artifacts.first)
            assert(cache.load(component, templates))
            assert(artifacts.first.file?)
          end
        end
      end
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_load_regenerates_templates_when_the_fingerprint_changes
    component = CurrentTemplateComponent
    component.__vc_compile
    compiler = component.__vc_compiler
    templates = compiler.send(:templates)
    cache = ViewComponent::PrecompiledTemplateCache

    Dir.mktmpdir do |path|
      directory = Pathname.new(path).realpath
      cache.stub(:artifact_directory, directory) do
        cache.stub(:runtime_enabled?, true) do
          cache.stub(:install_bootsnap_path_remapping, nil) do
            assert(cache.load(component, templates))
            original_artifacts = directory.glob("**/*.rb")
            cache.stub(:fingerprint, "changed") do
              assert(cache.load(component, templates))
            end

            new_artifacts = directory.glob("**/*.rb") - original_artifacts
            assert_equal(templates.length + 1, new_artifacts.length)
            assert(new_artifacts.all? { |artifact| $LOADED_FEATURES.include?(artifact.to_s) })
          end
        end
      end
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_runtime_cache_requires_bootsnap_bytecode_caching
    cache = ViewComponent::PrecompiledTemplateCache
    config = Struct.new(:eager_load, :cache_classes).new(true, true)
    app = Struct.new(:config).new(config)

    Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("production")) do
      cache.stub(:bootsnap_supported?, false) { refute(cache.runtime_enabled?(app)) }
      cache.stub(:bootsnap_supported?, true) { assert(cache.runtime_enabled?(app)) }
    end
  end

  def test_runtime_cache_is_limited_to_production_with_eager_loading_and_class_caching
    cache = ViewComponent::PrecompiledTemplateCache
    config = Struct.new(:eager_load, :cache_classes).new(true, true)
    app = Struct.new(:config).new(config)

    cache.stub(:bootsnap_supported?, true) do
      Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("development")) do
        refute(cache.runtime_enabled?(app))
      end

      Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("production")) do
        config.eager_load = false
        refute(cache.runtime_enabled?(app))

        config.eager_load = true
        config.cache_classes = false
        refute(cache.runtime_enabled?(app))

        config.cache_classes = true
        Coverage.stub(:running?, true) { refute(cache.runtime_enabled?(app)) }
      end
    end
  end
end
