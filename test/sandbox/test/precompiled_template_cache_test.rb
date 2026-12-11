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
      refute(cache.load(component, compiler.send(:templates)))
    end

  ensure
    state[:manifest] = previous_manifest if state
  end

  def test_loads_generated_files_from_the_default_directory_only_if_all_are_present
    component = CurrentTemplateComponent
    component.__vc_compile
    compiler = component.__vc_compiler
    templates = compiler.send(:templates)
    artifacts = ["template.rb", "dispatcher.rb"]
    cache = ViewComponent::PrecompiledTemplateCache

    Dir.mktmpdir do |path|
      root = Pathname.new(path).realpath
      directory = root.join("tmp/view_component")
      FileUtils.mkdir_p(directory)
      Rails.stub(:root, root) do
        manifest = {
          "version" => cache::MANIFEST_VERSION,
          "components" => {
            component.name => {
              "fingerprint" => cache.fingerprint(component, templates),
              "artifacts" => artifacts
            }
          }
        }
        directory.join("manifest.json").write(JSON.generate(manifest))
        template, dispatcher = compiler.precompiled_artifacts.map { |_, source|
          "class ::#{component.name}\n#{source}\nend\n"
        }
        directory.join(artifacts.first).write(template)

        cache.stub(:runtime_enabled?, true) do
          cache.stub(:state, {}) do
            refute(cache.load(component, templates))
            refute($LOADED_FEATURES.include?(directory.join(artifacts.first).to_s))

            directory.join(artifacts.last).write(dispatcher)
            cache.stub(:install_bootsnap_path_remapping, nil) do
              assert(cache.load(component, templates))
            end

            assert($LOADED_FEATURES.include?(directory.join(artifacts.last).to_s))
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
