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

    component.__vc_compiler.templates.each do |template|
      Tempfile.create(["precompiled-template-", ".rb"]) do |file|
        file.write(template.precompiled_artifact.source)
        file.flush
        load(file.path)
      end
    end

    assert_equal(expected_output, render_inline(component.new).to_html)
  ensure
    component&.__vc_compile(force: true)
  end

  def test_artifact_paths_change_when_generated_source_changes
    component = CurrentTemplateComponent
    component.__vc_compile
    artifact = component.__vc_compiler.templates.first.precompiled_artifact
    with_cache do |cache, _directory|
      original, = cache.send(:write_artifact, "component", 0, artifact)
      changed, = cache.send(:write_artifact, "component", 0, artifact.with(source: "#{artifact.source} "))
      refute_equal(original, changed)
    end
  end

  def test_precompiled_artifacts_support_multiple_templates
    return unless defined?(RubyVM::InstructionSequence)

    component = VariantTemplateAndInlineVariantTemplateComponent
    component.__vc_compile

    component.__vc_compiler.templates.each do |template|
      assert_silent { RubyVM::InstructionSequence.compile(template.precompiled_artifact.source) }
    end
  end

  def test_precompiled_artifacts_preserve_template_source_locations
    return unless defined?(RubyVM::InstructionSequence)

    component = CurrentTemplateComponent
    component.__vc_compile
    template = component.__vc_compiler.templates.find { |item| item.type == :file }
    expected_location = component.instance_method(template.call_method_name).source_location
    artifact = template.precompiled_artifact

    RubyVM::InstructionSequence
      .compile(
        artifact.source,
        artifact.source_path,
        artifact.source_path,
        artifact.source_line
      )
      .eval

    assert_equal(expected_location, component.instance_method(template.call_method_name).source_location)
  ensure
    component&.__vc_compile(force: true)
  end

  def test_load_only_uses_complete_build_time_artifacts
    component = CurrentTemplateComponent
    component.__vc_compile
    with_cache do |cache, directory|
      refute(cache.fetch(component))
      assert_empty(directory.children)

      write_manifest(cache, component)
      assert(cache.fetch(component))
      artifact = directory.glob("**/*.rb").first
      artifact.delete
      refute(cache.fetch(component))
      refute_path_exists(artifact)
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_missing_artifact_with_missing_snapshot_is_rejected
    component = CurrentTemplateComponent
    component.__vc_compile
    with_cache do |cache, directory|
      write_manifest(cache, component) do |entry|
        relative = entry.fetch("artifacts").keys.first
        directory.join(relative).delete
        entry.fetch("artifacts").fetch(relative)[2] = nil
      end

      refute(cache.fetch(component))
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_compiler_skips_build_time_setup_for_a_complete_manifest
    component = CurrentTemplateComponent
    component.__vc_compile(force: true)
    compiler = component.__vc_compiler
    expected_output = render_inline(component.new).to_html

    with_cache do |cache, _directory|
      write_manifest(cache, component)
      ViewComponent::CompileCache.invalidate_class!(component)

      component.stub(:__vc_sidecar_files, -> (*) { flunk("discovered sidecar files at runtime") }) do
        component.stub(:__vc_build_collection_arguments, -> { flunk("rebuilt collection arguments") }) do
          component.stub(:__vc_register_default_slots, -> { flunk("re-registered default slots") }) do
            compiler.compile
          end
        end
      end

      assert_predicate(component, :__vc_compiled?)
      assert_equal(expected_output, render_inline(component.new).to_html)
      assert_equal("digest", component.cache_digest)
      component.__vc_compile(force: true)
      refute_equal("digest", component.cache_digest)
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_build_validation_checks_component_initialization_parameters
    component = self.class.const_set(
      :BuildValidationComponent,
      Class.new(ViewComponent::Base) do
        def initialize(content:)
        end

        def call
          ""
        end
      end
    )

    component.__vc_compile

    error = assert_raises(ViewComponent::ReservedParameterError) do
      component.__vc_compile(raise_errors: true)
    end

    assert_match("content", error.message)
  ensure
    if self.class.const_defined?(:BuildValidationComponent, false)
      self.class.send(:remove_const, :BuildValidationComponent)
    end
  end

  def test_build_task_requires_eager_loading_class_caching_and_bootsnap
    cache = ViewComponent::PrecompiledTemplateCache
    cache.stub(:cacheable_environment?, false) do
      error = assert_raises(RuntimeError) { cache.precompile! }
      assert_match("requires eager loading and class caching", error.message)
    end

    cache.stub(:cacheable_environment?, true) do
      cache.stub(:bootsnap_supported?, false) do
        error = assert_raises(LoadError) { cache.precompile! }
        assert_match("Bootsnap's ISeq compile cache must be enabled", error.message)
      end
    end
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

  def test_runtime_cache_is_disabled_during_build_precompilation
    cache = ViewComponent::PrecompiledTemplateCache
    config = Struct.new(:eager_load, :cache_classes).new(true, true)
    app = Struct.new(:config).new(config)
    cache.stub(:bootsnap_supported?, true) do
      assert_raises(RuntimeError) do
        cache.precompile! do
          refute(cache.runtime_enabled?(app))
          raise "boot failed"
        end
      end

      assert(cache.runtime_enabled?(app))
    end
  end

  def test_runtime_cache_uses_eager_loading_and_class_caching_in_any_environment
    cache = ViewComponent::PrecompiledTemplateCache
    config = Struct.new(:eager_load, :cache_classes).new(true, true)
    app = Struct.new(:config).new(config)

    cache.stub(:bootsnap_supported?, true) do
      Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("development")) do
        assert(cache.runtime_enabled?(app))
      end

      Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("staging")) do
        assert(cache.runtime_enabled?(app))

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

  def test_precompiled_digests_are_only_used_for_default_locale_and_variants
    component = CurrentTemplateComponent
    component.__vc_compiler.precompiled_digests = {html: "precompiled"}
    view_paths = ActionController::Base.view_paths
    default_finder = ActionView::LookupContext.new(view_paths, formats: [:html])
    variant_finder = ActionView::LookupContext.new(view_paths, formats: [:html], variants: [:phone])
    locale_finder = ActionView::LookupContext.new(view_paths, formats: [:html], locale: [:fr])

    assert_equal("precompiled", component.cache_digest(finder: default_finder))
    refute_equal("precompiled", component.cache_digest(finder: variant_finder))
    refute_equal("precompiled", component.cache_digest(finder: locale_finder))
    I18n.with_locale(:fr) { refute_equal("precompiled", component.cache_digest) }

  ensure
    component&.__vc_compiler&.precompiled_digests = nil
  end

  def test_cyclic_dependencies_include_each_components_sources_once
    parent = CacheableParentComponent
    child = CacheableChildComponent
    ViewComponent::CacheDigest.register(parent)
    ViewComponent::CacheDigest.register(child)
    child.__vc_cache_digest_source = "<%# Template Dependency: #{ViewComponent::CacheDigest.virtual_path_for(parent)} %>"

    finder = ActionView::LookupContext.new(
      ActionController::Base.view_paths,
      formats: [:html],
      locale: I18n.available_locales,
      variants: :any
    )
    seen = {}
    ActionView::Digestor.tree(ViewComponent::CacheDigest.virtual_path_for(parent), finder, false, seen)
    nodes = seen.values.to_h { |node| [node.name, node] }
    parent_node = nodes.fetch(ViewComponent::CacheDigest.virtual_path_for(parent))
    child_node = nodes.fetch(ViewComponent::CacheDigest.virtual_path_for(child))
    assert_includes(parent_node.children, child_node)
    assert_includes(child_node.children, parent_node)

    paths = ViewComponent::CacheDigest::Resolver.instance.precompiled_source_paths(parent)
    assert_includes(paths, parent.identifier)
    assert_includes(paths, child.identifier)
    assert_includes(paths, child.identifier.sub(/\.rb$/, ".html.erb"))
    assert_equal(paths.uniq, paths)
  ensure
    child.__vc_cache_digest_source = nil
    clear_digest_cache
  end

  def test_source_file_and_directory_snapshots_detect_changes
    cache = ViewComponent::PrecompiledTemplateCache
    Dir.mktmpdir do |directory|
      file = File.join(directory, "source.rb")
      File.write(file, "first")
      file_snapshot = cache.send(:snapshot, file)
      directory_snapshot = cache.send(:snapshot, directory)

      File.write(file, "changed")
      refute_equal(file_snapshot, cache.send(:snapshot, file))

      File.write(File.join(directory, "new_template.html.erb"), "template")
      refute_equal(directory_snapshot, cache.send(:snapshot, directory))
    end
  end

  def test_source_paths_watch_all_sidecar_directories
    component = Struct.new(:identifier, :name).new
    resolver = ViewComponent::CacheDigest::Resolver.instance

    Dir.mktmpdir do |directory|
      component.identifier = File.join(directory, "widgets", "widget_component.rb")
      component.name = "WidgetComponent"
      expected = [
        File.join(directory, "widgets"),
        File.join(directory, "widgets", "widget_component")
      ]
      expected.each { |path| FileUtils.mkdir_p(path) }

      assert_equal(expected, resolver.send(:sidecar_directories_for, component))

      component.identifier = File.join(directory, "nested_widgets", "parent_component.rb")
      component.name = "ParentComponent::ChildComponent"
      expected = [
        File.join(directory, "nested_widgets"),
        File.join(directory, "nested_widgets", "child_component"),
        File.join(directory, "nested_widgets", "parent_component")
      ]
      expected.each { |path| FileUtils.mkdir_p(path) }

      assert_equal(expected, resolver.send(:sidecar_directories_for, component))
    end
  end

  def test_stale_manifest_is_rejected
    component = CurrentTemplateComponent
    component.__vc_compile
    with_cache do |cache, _directory|
      write_manifest(cache, component) { |entry| entry.fetch("sources")["missing.rb"] = [0, 0, 0] }
      refute(cache.fetch(component))
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_mismatched_manifest_rediscovers_templates_before_falling_back
    component = CurrentTemplateComponent
    expected = render_inline(component.new).to_html

    with_cache do |cache, _directory|
      write_manifest(cache, component) { |entry| entry.fetch("template_paths").clear }
      ViewComponent::CompileCache.invalidate_class!(component)
      assert_equal(expected, render_inline(component.new).to_html)
      assert_nil(component.__vc_compiler.precompiled_digests)
    end

  ensure
    component&.__vc_compile(force: true)
  end

  def test_prune_artifacts_removes_orphans_and_keeps_current_artifacts
    with_cache do |cache, directory|
      current = directory.join("component/current/0.rb")
      obsolete = directory.join("component/obsolete/0.rb")
      cache.send(:write_atomically, current, "current")
      cache.send(:write_atomically, obsolete, "obsolete")

      cache.send(:prune_artifacts, {"component" => {"artifacts" => {"component/current/0.rb" => []}}})

      assert_path_exists(current)
      refute_path_exists(obsolete)
      refute_path_exists(obsolete.dirname)
    end
  end

  private

  def with_cache
    cache = ViewComponent::PrecompiledTemplateCache
    Dir.mktmpdir do |path|
      directory = Pathname.new(path).realpath
      cache.stub(:artifact_directory, directory) do
        cache.stub(:runtime_enabled?, true) do
          cache.stub(:install_bootsnap_path_remapping, nil) do
            cache.stub(:precompile_artifact, nil) { yield(cache, directory) }
          end
        end
      end
    end
  end

  def write_manifest(cache, component)
    entry = component.__vc_compiler.stub(:precompiled_digests, {html: "digest"}) do
      cache.send(:build_entry, component)
    end

    yield entry if block_given?
    manifest = [cache.send(:manifest_version), {component.name => entry}]
    cache.send(:write_atomically, cache.send(:manifest_path), Marshal.dump(manifest))
    cache.send(:state).delete(:manifest)
  end
end
