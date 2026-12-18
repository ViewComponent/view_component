# frozen_string_literal: true

require "test_helper"
require "action_view/testing/resolvers"
require "timeout"

class CacheableTest < ViewComponent::TestCase
  def setup
    super
    Rails.cache.clear
  end

  def teardown
    Rails.cache.clear
    super
  end

  def test_registers_component_with_the_digest_registry
    assert_equal(
      "CacheableComponent",
      ViewComponent::CacheDigest.registry["cacheable_component"]
    )
  end

  # Registration runs on every class load, so an unchanged component must not
  # throw away digests other templates are still using.
  def test_registering_an_unchanged_component_leaves_memoized_digests_alone
    clear_digest_cache
    CacheableComponent.cache_digest
    memoized = digest_cache_size

    assert_operator(memoized, :>, 0)

    ViewComponent::CacheDigest.register(CacheableComponent)

    assert_equal(memoized, digest_cache_size)
  end

  def test_registering_a_new_component_expires_memoized_digests
    clear_digest_cache
    CacheableComponent.cache_digest

    assert_operator(digest_cache_size, :>, 0)

    ViewComponent::CacheDigest.registry.delete("cacheable_component")
    ViewComponent::CacheDigest.register(CacheableComponent)

    assert_equal(0, digest_cache_size)
  end

  def test_only_components_declaring_cache_on_cache_their_output
    assert_predicate(CacheableComponent, :__vc_caches_output?)
    refute_predicate(ErbComponent, :__vc_caches_output?)
  end

  def test_cache_on_declares_key_methods
    assert_equal([:title], CacheableComponent.__vc_cache_on)
  end

  def test_component_without_cache_on_does_not_cache_output
    refute_predicate(CacheableParentComponent, :__vc_caches_output?)
    assert_predicate(CacheableComponent, :__vc_caches_output?)
  end

  def test_cache_digest_is_computable_outside_a_request
    digest = CacheableComponent.cache_digest

    assert_kind_of(String, digest)
    refute_empty(digest)
  end

  def test_cache_digest_raises_when_a_ruby_dependency_fails_to_load
    error = assert_raises(RuntimeError) { CacheableRaisingRubyDependencyComponent.cache_digest }

    assert_equal("raising Ruby dependency", error.message)
  end

  def test_cache_digest_raises_when_a_template_dependency_fails_to_load
    error = assert_raises(RuntimeError) { CacheableRaisingTemplateDependencyComponent.cache_digest }

    assert_equal("raising template dependency", error.message)
  end

  def test_cache_digest_raises_when_an_explicit_dependency_fails_to_load
    error = assert_raises(RuntimeError) { CacheableRaisingExplicitDependencyComponent.cache_digest }

    assert_equal("raising Ruby dependency", error.message)
  end

  def test_cache_digest_raises_when_a_digest_source_cannot_be_read
    error = assert_raises(Errno::EISDIR) { CacheableUnreadableDigestSourceComponent.cache_digest }

    assert_includes(error.message, "cacheable_unreadable_digest_source_component.yml")
  end

  def test_digest_source_hashes_binary_ruby_files_without_scanning_them
    Dir.mktmpdir do |dir|
      path = File.join(dir, "encrypted_component.enc")
      component = CacheableComponent

      component.stub(:identifier, path) do
        File.binwrite(path, "\xFF\xFE render Template Dependency:".b)
        source = ViewComponent::CacheDigest::Resolver.instance.source_for(component)
        assert_includes(source, "Resolved Dependency: #{path} #{ActiveSupport::Digest.hexdigest(File.binread(path))}")

        File.binwrite(path, "\xFF\xFD".b)
        refute_equal(source, ViewComponent::CacheDigest::Resolver.instance.source_for(component))
      end
    end
  end

  def test_cache_digest_changes_when_the_template_changes
    assert_digest_changes(
      "app/components/cacheable_component.html.erb",
      "<div class=\"cacheable\">changed</div>\n"
    ) { CacheableComponent.cache_digest }
  end

  def test_cache_digest_changes_when_the_ruby_file_changes
    original = File.read(Rails.root.join("app/components/cacheable_component.rb"))

    assert_digest_changes(
      "app/components/cacheable_component.rb",
      original + "\n# a comment\n"
    ) { CacheableComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_child_component_template_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableParentComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_child_component_ruby_file_changes
    original = File.read(Rails.root.join("app/components/cacheable_child_component.rb"))

    assert_digest_changes(
      "app/components/cacheable_child_component.rb",
      original + "\n# a comment\n"
    ) { CacheableParentComponent.cache_digest }
  end

  def test_cache_digest_tracks_lexically_namespaced_children
    render_inline(CacheDigestNamespace::ParentComponent.new)
    assert_text("namespaced child")

    assert_digest_changes(
      "app/components/cache_digest_namespace/child_component.html.erb",
      "<span>updated namespaced child</span>\n"
    ) { CacheDigestNamespace::ParentComponent.cache_digest }
  end

  def test_relative_dependencies_respect_lexical_nesting
    source = <<~RUBY
      module CacheDigestNamespace
        class ParentComponent
          def call
            render ChildComponent.new
          end
        end
      end
    RUBY
    dependencies, partials = ViewComponent::CacheDigest.renders_in(source, "test/template")

    assert_includes(dependencies, "view_component/cache_digest/cache_digest_namespace/child_component")
    refute_includes(dependencies, "view_component/cache_digest/child_component")
    assert_empty(partials)
  end

  def test_absolute_dependencies_ignore_lexical_nesting
    source = "module CacheDigestNamespace; render ::ChildComponent.new; end"
    dependencies, = ViewComponent::CacheDigest.renders_in(source, "test/template")

    assert_equal(["view_component/cache_digest/child_component"], dependencies)
  end

  def test_dependency_discovery_restores_lexical_scope_after_nested_bodies
    source = <<~RUBY
      module CacheDigestNamespace
        class ParentComponent
          ChildComponent
        end
        ChildComponent
      end
      ChildComponent
    RUBY
    dependencies, partials = ViewComponent::CacheDigest.renders_in(source, "test/template")

    assert_equal(
      [
        "view_component/cache_digest/cache_digest_namespace/parent_component",
        "view_component/cache_digest/cache_digest_namespace/child_component",
        "view_component/cache_digest/child_component"
      ],
      dependencies
    )
    assert_empty(partials)
  end

  def test_qualified_class_declarations_do_not_add_enclosing_namespaces_to_nesting
    source = "class CacheDigestNamespace::ParentComponent; render ChildComponent.new; end"
    dependencies, = ViewComponent::CacheDigest.renders_in(source, "test/template")

    assert_includes(dependencies, "view_component/cache_digest/child_component")
    refute_includes(dependencies, "view_component/cache_digest/cache_digest_namespace/child_component")
  end

  def test_template_dependencies_resolve_constants_in_the_component
    dependencies = ViewComponent::CacheDigest::Resolver.instance.send(
      :template_dependencies,
      CacheDigestNamespace::TemplateComponent,
      "<%= render Child.new %>",
      "erb",
      "test/template"
    )

    assert_equal(["view_component/cache_digest/cache_digest_namespace/child_component"], dependencies)
  end

  def test_dependency_lookup_finds_inherited_constants
    source = "class CacheDigestNamespace::InheritedTemplateComponent; render Child.new; end"
    dependencies, = ViewComponent::CacheDigest.renders_in(source, "test/template")

    assert_includes(dependencies, "view_component/cache_digest/cache_digest_namespace/child_component")
  end

  def test_dependency_lookup_respects_non_component_constants_shadowing_components
    source = "class CacheDigestNamespace::TemplateComponent; value = ErbComponent; end"
    dependencies, = ViewComponent::CacheDigest.renders_in(source, "test/template")

    refute_includes(dependencies, "view_component/cache_digest/erb_component")
  end

  def test_qualified_dependency_lookup_does_not_fall_back_to_top_level_constants
    source = "module CacheDigestNamespace; value = TemplateComponent::MyComponent; end"
    dependencies, = ViewComponent::CacheDigest.renders_in(source, "test/template")

    refute_includes(dependencies, "view_component/cache_digest/my_component")
  end

  def test_cache_digest_changes_when_an_untracked_child_template_changes
    assert_digest_changes(
      "app/components/untracked_child_component.html.erb",
      "<span class=\"untracked-child\">changed</span>\n"
    ) { CacheableUntrackedParentComponent.cache_digest }
  end

  def test_cache_digest_changes_when_an_untracked_child_ruby_file_changes
    original = File.read(Rails.root.join("app/components/untracked_child_component.rb"))

    assert_digest_changes(
      "app/components/untracked_child_component.rb",
      original + "\n# a comment\n"
    ) { CacheableUntrackedParentComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_transitive_untracked_dependency_changes
    refute_predicate(UntrackedChildComponent, :__vc_caches_output?)
    refute_predicate(HTTPUntrackedComponent, :__vc_caches_output?)

    assert_digest_changes(
      "app/components/http_untracked_component.html.erb",
      "<span class=\"http-untracked\">changed</span>\n"
    ) { CacheableUntrackedParentComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_superclass_template_changes
    assert_digest_changes(
      "app/components/cacheable_component.html.erb",
      "<div class=\"cacheable\">changed</div>\n"
    ) { CacheableSubclassComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_superclass_ruby_file_changes
    original = File.read(Rails.root.join("app/components/cacheable_component.rb"))

    assert_digest_changes(
      "app/components/cacheable_component.rb",
      original + "\n# a comment\n"
    ) { CacheableSubclassComponent.cache_digest }
  end

  def test_cache_digest_changes_when_an_explicitly_declared_dependency_changes
    assert_digest_changes(
      "app/views/integration_examples/_erb_partial.html.erb",
      "<div>changed partial</div>\n"
    ) { CacheableExplicitDependencyComponent.cache_digest }
  end

  # A component rendered dynamically can be declared by class name, without
  # naming the internal path it's digested under.
  def test_cache_digest_changes_when_a_component_declared_by_class_name_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableDynamicConstantComponent.cache_digest }
  end

  def test_declared_component_class_names_resolve_to_the_component
    template = build_template("<%# Template Dependency: CacheableChildComponent %>")
    dependencies = ActionView::DependencyTracker.find_dependencies("test/template", template, [])

    assert_includes(dependencies, "view_component/cache_digest/cacheable_child_component")
    # The raw class name would resolve to nothing, so it's replaced rather than added.
    refute_includes(dependencies, "CacheableChildComponent")
  end

  def test_declared_template_paths_are_left_alone
    template = build_template("<%# Template Dependency: integration_examples/erb_partial %>")
    dependencies = ActionView::DependencyTracker.find_dependencies("test/template", template, [])

    assert_includes(dependencies, "integration_examples/erb_partial")
  end

  def test_declared_names_that_are_not_components_are_left_alone
    assert_empty(
      ViewComponent::CacheDigest.explicit_component_dependencies(
        "# Template Dependency: NotAConstantAnywhere"
      )
    )
    assert_empty(
      ViewComponent::CacheDigest.explicit_component_dependencies(
        "# Template Dependency: ActiveSupport::Digest"
      )
    )
    assert_empty(ViewComponent::CacheDigest.explicit_component_dependencies("no declarations here"))
  end

  def test_declared_components_resolve_without_opting_into_caching
    refute_predicate(ErbComponent, :__vc_caches_output?)

    with_registry("cacheable_component" => "CacheableComponent") do
      template = build_template("<%# Template Dependency: ErbComponent %>")
      dependencies = ActionView::DependencyTracker.find_dependencies("test/template", template, [])

      assert_includes(dependencies, "view_component/cache_digest/erb_component")
      refute_includes(dependencies, "ErbComponent")
      assert_equal(ErbComponent, ViewComponent::CacheDigest.component_for("view_component/cache_digest/erb_component"))
    end
  end

  def test_cache_digest_changes_when_a_declared_untracked_component_changes
    assert_digest_changes(
      "app/components/erb_component.html.erb",
      "<div>changed</div>\n"
    ) { CacheablePlainDependencyComponent.cache_digest }
  end

  def test_declared_components_register_acronym_names_and_custom_virtual_paths
    with_registry("cacheable_component" => "CacheableComponent") do
      dependencies = ViewComponent::CacheDigest.explicit_component_dependencies(
        "# Template Dependency: HTTPUntrackedComponent\n# Template Dependency: UntrackedChildComponent"
      )

      assert_equal(
        [
          ["HTTPUntrackedComponent", "view_component/cache_digest/http_untracked_component"],
          ["UntrackedChildComponent", "view_component/cache_digest/custom/untracked_child"]
        ],
        dependencies
      )
      assert_equal(
        HTTPUntrackedComponent,
        ViewComponent::CacheDigest.component_for("view_component/cache_digest/http_untracked_component")
      )
      assert_equal(
        UntrackedChildComponent,
        ViewComponent::CacheDigest.component_for("view_component/cache_digest/custom/untracked_child")
      )
    end
  end

  # Components rendered from an inline template are invisible to Action View's
  # trackers, which only read template files.
  def test_cache_digest_changes_when_a_child_of_an_inline_template_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableInlineTemplateComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_partial_of_an_inline_template_changes
    assert_digest_changes(
      "app/views/integration_examples/_erb_partial.html.erb",
      "<div>changed partial</div>\n"
    ) { CacheableInlinePartialComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_child_of_a_haml_template_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableHamlComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_child_of_a_slim_template_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableSlimComponent.cache_digest }
  end

  # Components rendered from a `#call` method live in Ruby, not in a template.
  def test_cache_digest_changes_when_a_child_of_a_call_method_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableCallComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_call_method_child_ruby_file_changes
    original = File.read(Rails.root.join("app/components/cacheable_child_component.rb"))

    assert_digest_changes(
      "app/components/cacheable_child_component.rb",
      original + "\n# a comment\n"
    ) { CacheableCallComponent.cache_digest }
  end

  # Partials referenced by string path from Ruby are found with Rails' own
  # render parser, the same one `RubyTracker` runs over compiled templates.
  def test_cache_digest_changes_when_a_partial_of_a_call_method_changes
    assert_digest_changes(
      "app/views/integration_examples/_erb_partial.html.erb",
      "<div>changed partial</div>\n"
    ) { CacheableCallPartialComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_a_slot_is_declared_with_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableSlotClassComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_a_slot_names_changes
    assert_digest_changes(
      "app/components/http_untracked_component.html.erb",
      "<span class=\"http-untracked\">changed</span>\n"
    ) { CacheableSlotClassNameComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_a_polymorphic_slot_names_changes
    assert_digest_changes(
      "app/components/untracked_child_component.html.erb",
      "<span class=\"untracked-child\">changed</span>\n"
    ) { CacheableSlotClassNameComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_built_by_a_method_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableMethodBuiltComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_assigned_to_a_local_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableLocalAliasComponent.cache_digest }
  end

  def test_cache_digest_changes_when_an_included_module_changes
    original = File.read(Rails.root.join("app/helpers/cacheable_child_helper.rb"))

    assert_digest_changes(
      "app/helpers/cacheable_child_helper.rb",
      original + "\n# a comment\n"
    ) { CacheableHelperComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_an_included_module_renders_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableHelperComponent.cache_digest }
  end

  def test_cache_digest_changes_when_a_component_reached_along_two_paths_changes
    assert_digest_changes(
      "app/components/cacheable_child_component.html.erb",
      "<span class=\"cacheable-child\">changed</span>\n"
    ) { CacheableDiamondComponent.cache_digest }
  end

  # The Digestor looks a template up once per edge, so without memoizing a
  # component rendered from two places is built twice.
  def test_digest_builds_each_component_once
    clear_digest_cache
    built = []
    resolver = ViewComponent::CacheDigest::Resolver.instance
    source_for = resolver.method(:source_for)

    resolver.stub(:source_for, -> (component) { built << component && source_for.call(component) }) do
      CacheableDiamondComponent.cache_digest
    end

    assert_equal(built.uniq, built)
    assert_includes(built, CacheableChildComponent)
  ensure
    clear_digest_cache
  end

  def test_cold_digest_shares_sidecar_directory_listings
    clear_digest_cache
    directory = File.dirname(CacheableDiamondComponent.identifier)
    scans = 0
    glob = Dir.method(:glob)
    scan = lambda do |pattern, *args|
      scans += 1 if pattern == "#{directory}/*"
      glob.call(pattern, *args)
    end

    Dir.stub(:glob, scan) { CacheableDiamondComponent.cache_digest }

    assert_equal(1, scans)
  ensure
    clear_digest_cache
  end

  def test_file_caching_preserves_the_digest
    clear_digest_cache
    uncached = -> (&block) { block.call }
    without_memoization = -> (_key, &block) { block.call }
    expected = ViewComponent::CompileCache.stub(:with_sidecar_files_cache, uncached) do
      ViewComponent::CacheDigest.stub(:memoize, without_memoization) do
        CacheableDiamondComponent.cache_digest
      end
    end

    clear_digest_cache

    assert_equal(expected, CacheableDiamondComponent.cache_digest)
  ensure
    clear_digest_cache
  end

  def test_shared_source_files_are_hashed_once_per_computation
    resolver = ViewComponent::CacheDigest::Resolver.instance
    source = File.binread(CacheableComponent.identifier)
    hashes = 0
    hexdigest = ActiveSupport::Digest.method(:hexdigest)
    hash_source = lambda do |content|
      hashes += 1 if content.b == source
      hexdigest.call(content)
    end

    expected = resolver.source_for(CacheableComponent)

    ActiveSupport::Digest.stub(:hexdigest, hash_source) do
      ViewComponent::CacheDigest.memoizing do
        assert_equal(expected, resolver.source_for(CacheableComponent))
        resolver.source_for(CacheableSubclassComponent)
        assert_equal(1, hashes)
      end

      assert_equal(expected, resolver.source_for(CacheableComponent))
      assert_equal(2, hashes)
    end
  end

  def test_cold_digests_share_ruby_reads_between_hashing_and_dependency_discovery
    if File::ALT_SEPARATOR ||
        (Encoding.default_internal && Encoding.default_internal != Encoding.default_external)
      skip("Text reads can change source bytes")
    end

    clear_digest_cache
    path = CacheableComponent.identifier
    reads = 0
    read = File.method(:read)
    binread = File.method(:binread)

    File.stub(
      :read,
      lambda { |filename, *args|
        reads += 1 if filename == path
        read.call(filename, *args)
      }
    ) do
      File.stub(
        :binread,
        lambda { |filename, *args|
          reads += 1 if filename == path
          binread.call(filename, *args)
        }
      ) do
        CacheableComponent.cache_digest
        assert_equal(1, reads)

        clear_digest_cache
        CacheableComponent.cache_digest
        assert_equal(2, reads)
      end
    end

  ensure
    clear_digest_cache
  end

  def test_source_hashes_use_binary_reads_when_text_reads_transcode
    path = CacheableComponent.identifier
    expected = ActiveSupport::Digest.hexdigest(File.binread(path))

    Encoding.stub(:default_internal, Encoding::UTF_16LE) do
      File.stub(:read, -> (*) { flunk("read transcoded source") }) do
        assert_equal(expected, ViewComponent::CacheDigest::Resolver.instance.send(:file_digest, path))
      end
    end
  end

  def test_shared_source_reads_preserve_encoded_bytes_and_line_endings
    Dir.mktmpdir do |directory|
      path = File.join(directory, "source.rb")
      File.binwrite(path, "# caf\u00e9\r\n")
      expected = ActiveSupport::Digest.hexdigest(File.binread(path))

      ViewComponent::CompileCache.with_sidecar_files_cache do
        assert_equal(expected, ViewComponent::CacheDigest::Resolver.instance.send(:file_digest, path))
      end
    end
  end

  # The children of a dependency whose digest is cached are left out of the
  # tree, so an expiry while the tree is built has to start the digest over.
  def test_digest_recomputes_when_digests_expire_while_the_tree_is_built
    clear_digest_cache
    expected = CacheableDiamondComponent.cache_digest
    # Keep the digests of its dependencies, so the next digest prunes them.
    ViewComponent::CacheDigest.default_finder.digest_cache.delete(
      "view_component/cache_digest/cacheable_diamond_component.html"
    )
    resolver = ViewComponent::CacheDigest::Resolver.instance
    source_for = resolver.method(:source_for)
    # Registering a component, as lazy loading does mid-tree, expires every digest.
    expire = lambda do |component|
      if component == CacheableLocalAliasComponent
        ViewComponent::CacheDigest.registry.delete("cacheable_component")
        ViewComponent::CacheDigest.register(CacheableComponent)
      end

      source_for.call(component)
    end

    resolver.stub(:source_for, expire) do
      assert_equal(expected, CacheableDiamondComponent.cache_digest)
    end

  ensure
    clear_digest_cache
  end

  def test_modules_with_temporary_names_are_not_digested
    skip("Module#set_temporary_name requires Ruby 3.3+") unless Module.method_defined?(:set_temporary_name)

    component = CacheableHelperComponent.dup
    resolver = ViewComponent::CacheDigest::Resolver.instance
    source = resolver.source_for(component)
    mod = Module.new
    component.include(mod)

    ["ViewComponent::Properties(Extension)", "MissingNamespace::Properties(Extension)"].each do |name|
      mod.set_temporary_name(name)
      assert_equal(source, resolver.source_for(component))
    end
  end

  # Every component includes modules from ViewComponent itself, which would
  # otherwise tie every digest to the installed version of the gem.
  def test_modules_view_component_includes_are_not_digested
    source = ViewComponent::CacheDigest::Resolver.instance.source_for(CacheableComponent)

    assert_includes(source, "app/components/cacheable_component.rb")
    refute_includes(source, ViewComponent::CacheDigest::Resolver::VIEW_COMPONENT_LIB)
  end

  # A component names itself and its superclass in its own source, but both
  # are digested as part of it already.
  def test_a_component_does_not_depend_on_itself_or_its_superclasses
    source = ViewComponent::CacheDigest::Resolver.instance.source_for(CacheableSubclassComponent)

    refute_includes(source, "Template Dependency: view_component/cache_digest/cacheable_component")
    refute_includes(source, "Template Dependency: view_component/cache_digest/cacheable_subclass_component")
  end

  def test_components_referenced_outside_render_calls_are_found_in_ruby_source
    source = <<~RUBY
      renders_one :header, CacheableChildComponent

      def row
        ::ErbComponent.new(message: "a")
      end

      def size
        CacheableComponent::SIZES.fetch(@size, IntegrationExamplesController) || self.class::Missing
      end
    RUBY

    assert_equal(
      [
        [
          "view_component/cache_digest/cacheable_child_component",
          "view_component/cache_digest/erb_component",
          "view_component/cache_digest/cacheable_component"
        ],
        []
      ],
      ViewComponent::CacheDigest.renders_in(source, "view_component/cache_digest/post_component")
    )
  end

  def test_partial_paths_are_extracted_from_ruby_source
    source = <<~RUBY
      def call
        render "posts/byline"
      end
    RUBY

    assert_equal(
      [[], ["posts/byline"]],
      ViewComponent::CacheDigest.renders_in(source, "view_component/cache_digest/post_component")
    )
  end

  def test_component_references_and_partial_renders_are_found_together
    source = <<~RUBY
      child = CacheableChildComponent
      render child.new do
        render "posts/byline"
        render ErbComponent.new(message: "a")
      end
      render "news/new"
      CacheableChildComponent
    RUBY

    assert_equal(
      [
        [
          "view_component/cache_digest/cacheable_child_component",
          "view_component/cache_digest/erb_component"
        ],
        ["news/new", "posts/byline"]
      ],
      ViewComponent::CacheDigest.renders_in(source, "view_component/cache_digest/post_component")
    )
  end

  # The parser speculatively infers `things/_thing` from dynamic renders. Those
  # resolve to nothing, so they're discarded rather than emitted as noise.
  def test_speculative_partial_paths_are_discarded
    source = <<~RUBY
      def call
        render @thing
        render OtherComponent.new
      end
    RUBY

    assert_empty(
      ViewComponent::CacheDigest::Resolver
        .instance
        .send(:ruby_dependencies, source, "view_component/cache_digest/post_component")
    )
  end

  def test_literal_relative_partial_paths_are_kept_in_ruby_source
    assert_equal(
      ["view_component/cache_digest/bare_name"],
      ViewComponent::CacheDigest::Resolver.instance.send(
        :ruby_dependencies,
        "render \"bare_name\"",
        "view_component/cache_digest/post_component"
      )
    )
  end

  def test_facade_dependencies_are_filtered_in_ruby_and_each_template_language
    resolver = ViewComponent::CacheDigest::Resolver.instance
    virtual_path = "view_component/cache_digest/post_component"

    assert_empty(resolver.send(:ruby_dependencies, "render UI.button", virtual_path))

    {
      erb: "<%= render UI.button %>",
      haml: "= render UI.button",
      slim: "= render UI.button"
    }.each do |extension, source|
      assert_empty(resolver.send(:template_dependencies, CacheableComponent, source, extension, virtual_path))
    end
  end

  def test_partial_paths_are_not_extracted_from_sources_without_render
    assert_equal([[], []], ViewComponent::CacheDigest.renders_in("def call; end", "a/b"))
  end

  # Action View has shipped the parser as a class (7.1, main) and as a module
  # with a `Default` implementation (7.2 through 8.1). Exercised with doubles so
  # both shapes are covered whichever version is running.
  def test_render_parser_supports_both_action_view_shapes
    parser_class = Class.new

    assert_equal(parser_class, ViewComponent::CacheDigest.resolve_render_parser(parser_class))

    default = Class.new
    parser_module = Module.new
    parser_module.const_set(:Default, default)

    assert_equal(default, ViewComponent::CacheDigest.resolve_render_parser(parser_module))
  end

  def test_render_parser_is_resolved_for_the_running_action_view
    assert_respond_to(ViewComponent::CacheDigest::RENDER_PARSER, :new)
  end

  def test_cache_digest_is_unaffected_by_unrelated_changes
    clear_digest_cache
    before = CacheableComponent.cache_digest

    modify_file("app/components/erb_component.html.erb", "<div>unrelated</div>\n") do
      clear_digest_cache

      assert_equal(before, CacheableComponent.cache_digest)
    end
  end

  def test_digests_of_different_components_differ
    refute_equal(CacheableComponent.cache_digest, CacheableParentComponent.cache_digest)
  end

  def test_cache_key_includes_cache_on_values
    a = CacheableComponent.new(title: "a").cache_key
    b = CacheableComponent.new(title: "b").cache_key

    refute_equal(a, b)
  end

  def test_cache_key_includes_the_digest
    key = CacheableComponent.new(title: "a").cache_key

    assert_includes(key, CacheableComponent.cache_digest)
  end

  # A `cache` block in a component template is digested from the component's
  # own path, which resolves to no template: component templates aren't in the
  # view paths. Without a digest of its own the fragment never invalidates.
  def test_a_cache_block_in_a_component_template_is_digested
    refute_predicate(CacheBlockComponent, :__vc_caches_output?)

    with_caching do
      key = capture_fragment_key { render_inline(CacheBlockComponent.new) }

      assert_equal(
        [:views, "cache_block_component:#{CacheBlockComponent.cache_digest}", "cache-block-fragment"],
        key
      )
    end
  end

  # A subclass renders its parent's template, so the digest has to come from the
  # component being rendered rather than from whichever class owns the file.
  # Otherwise the two share a fragment despite having different digests.
  def test_a_subclass_rendering_an_inherited_template_uses_its_own_digest
    with_caching do
      key = capture_fragment_key { render_inline(CacheBlockSubclassComponent.new) }

      assert_equal(
        [
          :views,
          "cache_block_subclass_component:#{CacheBlockSubclassComponent.cache_digest}",
          "cache-block-fragment"
        ],
        key
      )
    end
  end

  # A `cache` block in a partial the component renders is Rails' business, not
  # ours: the partial resolves through the view paths like any other template.
  def test_digest_path_for_anything_else_is_left_to_rails
    component = CacheBlockComponent.new
    render_inline(component)
    template = build_template("", virtual_path: "integration_examples/_erb_partial")

    assert_equal(
      "integration_examples/_erb_partial:#{digest_of("integration_examples/_erb_partial")}",
      component.digest_path_from_template(template)
    )
  end

  def test_undefined_cache_on_method_raises
    component = Class.new(CacheableComponent) do
      cache_on(:nonexistent)
    end

    error = assert_raises(ViewComponent::UndefinedCacheKeyMethodError) do
      component.new(title: "a").cache_key
    end

    assert_includes(error.message, "nonexistent")
  end

  def test_renders_normally_when_caching_is_disabled
    render_inline(CacheableComponent.new(title: "hello"))

    assert_selector(".cacheable", text: "hello")
  end

  def test_nothing_is_written_to_the_cache_when_caching_is_disabled
    render_inline(CacheableComponent.new(title: "hello"))

    assert_nil(Rails.cache.read(CacheableComponent.new(title: "hello").cache_key(vc_test_controller.view_context)))
  end

  def test_output_is_served_from_the_cache_on_a_second_render
    with_caching do
      render_inline(CacheableComponent.new(title: "first"))
      assert_selector(".cacheable", text: "first")

      # Change the template underneath a warm cache. The digest is memoized, so
      # a second render of the same key must return the cached markup.
      modify_file("app/components/cacheable_component.html.erb", "<div class=\"cacheable\">ignored</div>\n") do
        render_inline(CacheableComponent.new(title: "first"))

        assert_selector(".cacheable", text: "first")
      end
    end
  end

  def test_cache_hits_preserve_the_callers_virtual_path
    with_caching do
      context = vc_test_controller.view_context
      context.instance_variable_set(:@virtual_path, "pages/show")

      2.times do
        CacheableComponent.new(title: "same").render_in(context)

        assert_equal("pages/show", context.instance_variable_get(:@virtual_path))
      end
    end
  end

  def test_rejected_cached_content_preserves_the_callers_virtual_path
    context = vc_test_controller.view_context
    context.instance_variable_set(:@virtual_path, "pages/show")

    assert_raises(ViewComponent::ContentPassedToCachedComponentError) do
      CacheableComponent.new(title: "same").render_in(context) { "content" }
    end

    assert_equal("pages/show", context.instance_variable_get(:@virtual_path))
  end

  def test_different_cache_on_values_produce_different_output
    with_caching do
      render_inline(CacheableComponent.new(title: "one"))
      assert_selector(".cacheable", text: "one")

      render_inline(CacheableComponent.new(title: "two"))
      assert_selector(".cacheable", text: "two")
    end
  end

  def test_cached_output_respects_the_ordered_variant_fallbacks
    with_caching do
      with_variant(:unknown, :phone, :tablet) do
        render_inline(CacheableVariantsComponent.new)
        assert_text("Phone")
      end

      with_variant(:unknown, :tablet, :phone) do
        render_inline(CacheableVariantsComponent.new)
        assert_text("Tablet")
      end
    end
  end

  def test_cached_output_is_html_safe
    with_caching do
      render_inline(CacheableComponent.new(title: "<b>bold</b>"))
      first = page.native.to_html

      render_inline(CacheableComponent.new(title: "<b>bold</b>"))

      assert_equal(first, page.native.to_html)
      assert_no_selector("b")
    end
  end

  def test_components_without_cache_on_are_not_output_cached
    with_caching do
      render_inline(CacheableParentComponent.new)
      assert_selector(".cacheable-child", text: "child")

      modify_file(
        "app/components/cacheable_child_component.html.erb",
        "<span class=\"cacheable-child\">changed</span>\n"
      ) do
        with_new_cache do
          render_inline(CacheableParentComponent.new)

          assert_selector(".cacheable-child", text: "changed")
        end
      end
    end

  ensure
    recompile(CacheableChildComponent)
  end

  def test_passing_a_block_to_a_cached_component_raises
    error = assert_raises(ViewComponent::ContentPassedToCachedComponentError) do
      render_inline(CacheableComponent.new(title: "a")) { "content" }
    end

    assert_includes(error.message, "CacheableComponent")
  end

  def test_passing_with_content_to_a_cached_component_raises
    assert_raises(ViewComponent::ContentPassedToCachedComponentError) do
      render_inline(CacheableComponent.new(title: "a").with_content("content"))
    end
  end

  def test_setting_a_slot_on_a_cached_component_raises
    error = assert_raises(ViewComponent::ContentPassedToCachedComponentError) do
      render_inline(CacheableSlotComponent.new(title: "a").tap { |c| c.with_header { "set" } })
    end

    assert_includes(error.message, "CacheableSlotComponent")
  end

  # A slot the component fills in for itself isn't caller-provided, so it's
  # part of the component's own output and safe to cache.
  def test_a_default_filled_slot_does_not_raise
    render_inline(CacheableSlotComponent.new(title: "a"))

    assert_selector(".header", text: "default header")
    assert_selector(".title", text: "a")
  end

  def test_default_filled_slots_are_cached
    with_caching do
      render_inline(CacheableSlotComponent.new(title: "cached"))

      refute_nil(
        Rails.cache.read(
          CacheableSlotComponent.new(title: "cached").cache_key(vc_test_controller.view_context)
        )
      )
    end
  end

  def test_reading_a_default_slot_does_not_make_it_caller_supplied
    CacheableSlotComponent.__vc_compile(raise_errors: true)
    component = CacheableSlotComponent.new(title: "cached")
    assert_same(component.header, component.header)

    with_caching do
      render_inline(component)

      assert_selector(".header", text: "default header")
      refute_nil(Rails.cache.read(component.cache_key(vc_test_controller.view_context)))
    end
  end

  # Raised regardless of whether caching is on, so the conflict is caught in
  # development and test rather than only in production.
  def test_content_raises_even_when_caching_is_enabled
    with_caching do
      assert_raises(ViewComponent::ContentPassedToCachedComponentError) do
        render_inline(CacheableComponent.new(title: "a")) { "content" }
      end
    end
  end

  def test_components_without_cache_on_still_accept_content
    render_inline(CacheableParentComponent.new) { "content" }

    assert_selector(".cacheable-child", text: "child")
  end

  def test_anonymous_components_are_not_registered
    before = ViewComponent::CacheDigest.registry.dup

    Class.new(CacheableComponent)

    assert_equal(before, ViewComponent::CacheDigest.registry)
  end

  def test_virtual_path_for_returns_nil_without_a_virtual_path
    assert_nil(ViewComponent::CacheDigest.virtual_path_for(Class.new(CacheableComponent)))
  end

  def test_component_for_ignores_paths_outside_the_prefix
    assert_nil(ViewComponent::CacheDigest.component_for("integration_examples/cached_component"))
  end

  def test_component_for_returns_nil_for_unregistered_paths
    assert_nil(ViewComponent::CacheDigest.component_for("view_component/cache_digest/nope"))
  end

  def test_dependencies_are_not_scanned_for_sources_without_render
    assert_empty(component_dependencies_in(build_template("no calls here")))
  end

  def test_dependencies_are_found_for_component_renders
    assert_equal(
      ["view_component/cache_digest/cacheable_component"],
      component_dependencies_in(build_template("<%= render CacheableComponent.new(title: 'a') %>"))
    )
  end

  def test_template_dependencies_reuse_sources_compiled_at_boot
    template = build_template("<%= render 'posts/byline' %>")

    compiled = ViewComponent::CacheDigest.retaining_compiled_sources do
      ViewComponent::CacheDigest.compiled(template.handler, template.source, "precompiled")
      ViewComponent::CacheDigest.compiled_source(template)
    end

    assert_equal("precompiled", compiled)
    refute_equal("precompiled", ViewComponent::CacheDigest.compiled_source(template))
  end

  def test_dependencies_are_found_for_components_that_did_not_opt_in
    assert_equal(
      ["view_component/cache_digest/erb_component"],
      component_dependencies_in(build_template("<%= render ErbComponent.new(message: 'a') %>"))
    )
  end

  def test_discovered_components_register_acronym_names_and_custom_virtual_paths
    with_registry("cacheable_component" => "CacheableComponent") do
      dependencies = component_dependencies_in(
        build_template("<%= render HTTPUntrackedComponent.new %><%= render UntrackedChildComponent.new %>")
      )

      assert_equal(
        ["view_component/cache_digest/http_untracked_component", "view_component/cache_digest/custom/untracked_child"],
        dependencies
      )
      assert_equal("HTTPUntrackedComponent", ViewComponent::CacheDigest.registry["http_untracked_component"])
      assert_equal("UntrackedChildComponent", ViewComponent::CacheDigest.registry["custom/untracked_child"])
      assert_equal(
        HTTPUntrackedComponent,
        ViewComponent::CacheDigest.component_for("view_component/cache_digest/http_untracked_component")
      )
      assert_equal(
        UntrackedChildComponent,
        ViewComponent::CacheDigest.component_for("view_component/cache_digest/custom/untracked_child")
      )
      refute_predicate(HTTPUntrackedComponent, :__vc_caches_output?)
      refute_predicate(UntrackedChildComponent, :__vc_caches_output?)
    end
  end

  def test_dependencies_ignore_constants_that_are_not_components
    assert_empty(component_dependencies_in(build_template("<%= render IntegrationExamplesController %>")))
  end

  def test_dependency_discovery_works_without_any_registered_components
    with_registry({}) do
      source = "<%# Template Dependency: UntrackedChildComponent %><%= render HTTPUntrackedComponent.new %>"
      dependencies = ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])

      assert_includes(dependencies, "view_component/cache_digest/http_untracked_component")
      assert_includes(dependencies, "view_component/cache_digest/custom/untracked_child")
      refute_predicate(HTTPUntrackedComponent, :__vc_caches_output?)
      refute_predicate(UntrackedChildComponent, :__vc_caches_output?)
    end
  end

  def test_templates_without_renders_are_not_compiled
    ViewComponent::CacheDigest.stub(:compiled_source, -> (*) { flunk("compiled the template") }) do
      assert_empty(
        ActionView::DependencyTracker.find_dependencies("test/template", build_template("no calls here"), [])
      )
    end
  end

  def test_static_erb_markup_is_not_compiled_for_dependencies
    sources = [
      "<span>Hello, world!</span>",
      "<span>render ErbComponent</span>",
      "<%# ErbComponent %><span>Hello</span>",
      "<%%= helpers.embed(ErbComponent.new) %>",
      "<span>Hello</span><%= @message %>"
    ]

    ViewComponent::CacheDigest.stub(:compiled_source, -> (*) { flunk("compiled static markup") }) do
      sources.each do |source|
        template = build_template(source)
        rails_dependencies = ActionView::DependencyTracker
          .method(:find_dependencies)
          .super_method
          .call("test/template", template, [])

        assert_equal(rails_dependencies, ActionView::DependencyTracker.find_dependencies("test/template", template, []))
        assert_empty(
          ViewComponent::CacheDigest::Resolver.instance.send(
            :template_dependencies,
            CacheableComponent,
            source,
            :erb,
            "test/template"
          )
        )
      end
    end
  end

  def test_literal_template_handlers_are_not_compiled_for_dependencies
    source = "<%= helpers.embed(ErbComponent.new) %>"

    ViewComponent::CacheDigest.stub(:compiled_source, -> (*) { flunk("compiled a literal template") }) do
      %i[raw html].each do |extension|
        template = build_template(source, handler: ActionView::Template.handler_for_extension(extension))

        assert_empty(ActionView::DependencyTracker.find_dependencies("test/template", template, []))
        assert_empty(
          ViewComponent::CacheDigest::Resolver.instance.send(
            :template_dependencies,
            CacheableComponent,
            source,
            extension,
            "test/template"
          )
        )
      end
    end
  end

  def test_erb_dependency_filter_handles_many_unterminated_tags
    source = "<%A" + ("<%a" * 100_000)
    handler = ActionView::Template.handler_for_extension(:erb)

    Timeout.timeout(2) do
      refute(ViewComponent::CacheDigest.template_dependencies?(source, handler))
    end
  end

  def test_static_templates_keep_explicit_component_dependencies
    source = "<%# Template Dependency: ErbComponent %><span>Hello</span>"
    ViewComponent::CacheDigest.stub(:compiled_source, -> (*) { flunk("compiled a dependency comment") }) do
      dependencies = ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])

      assert_includes(dependencies, "view_component/cache_digest/erb_component")
    end
  end

  def test_helper_component_dependencies_are_found_in_each_template_language
    {
      erb: "<span>Hello</span><%% ignored %><%-\nchild = ErbComponent.new\n-%><%= helpers.embed(child) %>",
      haml: "%span Hello\n= helpers.embed(ErbComponent.new)",
      slim: "span Hello\n= helpers.embed(ErbComponent.new)",
      ruby: "helpers.embed(ErbComponent.new)"
    }.each do |extension, source|
      template = build_template(source, handler: ActionView::Template.handler_for_extension(extension))
      dependencies = ActionView::DependencyTracker.find_dependencies("test/template", template, [])

      assert_includes(dependencies, "view_component/cache_digest/erb_component")
      assert_includes(
        ViewComponent::CacheDigest::Resolver.instance.send(
          :template_dependencies,
          CacheableComponent,
          source,
          extension,
          "test/template"
        ),
        "view_component/cache_digest/erb_component"
      )
    end
  end

  def test_synthetic_templates_keep_dependencies_without_recompiling
    virtual_path = ViewComponent::CacheDigest.virtual_path_for(CacheableParentComponent)
    source = ViewComponent::CacheDigest::Resolver.instance.source_for(CacheableParentComponent)
    template = build_template(source, virtual_path: virtual_path)

    ViewComponent::CacheDigest.stub(:compiled_source, -> (*) { flunk("recompiled the synthetic template") }) do
      dependencies = ActionView::DependencyTracker.find_dependencies(virtual_path, template, [])

      assert_includes(dependencies, "view_component/cache_digest/cacheable_child_component")
    end
  end

  def test_unresolved_dynamic_partial_dependencies_are_discarded
    sources = [
      "render UI.button(label: 'Save')",
      "render ViewComponent::CacheDigest.button(:save)",
      "render(::UI.button)",
      "render_to_string UI.cancel_button",
      "render partial: UI.button",
      "button = UI.button; render button",
      "render @button"
    ]

    each_render_tracker do
      sources.each do |source|
        dependencies = ActionView::DependencyTracker.find_dependencies(
          "test/template",
          build_template("<%= #{source} %>"),
          []
        )

        assert_empty(dependencies, source)
        assert_equal([[], []], ViewComponent::CacheDigest.renders_in(source, "test/template", view_paths: []))
      end
    end
  end

  def test_existing_dynamic_partial_dependencies_are_kept
    view_paths = ActionView::PathSet.new(
      [
        ActionView::FixtureResolver.new("buttons/_button.html.erb" => "Button")
      ]
    )
    source = "render @button"

    each_render_tracker do
      assert_equal(
        ["buttons/button"],
        ActionView::DependencyTracker.find_dependencies("test/template", build_template("<%= #{source} %>"), view_paths)
      )
    end

    assert_equal(
      [[], ["buttons/button"]],
      ViewComponent::CacheDigest.renders_in(source, "test/template", view_paths: view_paths)
    )
  end

  def test_unresolvable_interpolated_partial_dependencies_are_discarded
    sources = [
      "render(\"\#{path}/\#{association}_fields\")",
      "render partial: \"\#{path}/\#{association}_fields\"",
      "render_to_string \"\#{path}/\#{association}_fields\"",
      "render \"buttons/\#{kind}_fields\"",
      "render \"\#{path}/\#{name}\"",
      "render \"\#{kind}_fields\""
    ]

    each_render_tracker do
      sources.each do |source|
        dependencies = ActionView::DependencyTracker.find_dependencies(
          "test/template",
          build_template("<%= #{source} %>"),
          []
        )

        # Older ERB trackers leave interpolation markers, which the digestor skips.
        assert_empty(dependencies.reject { |path| path.include?("#") }, source)
        [nil, []].each do |view_paths|
          assert_equal(
            [[], []],
            ViewComponent::CacheDigest.renders_in(source, "test/template", view_paths: view_paths),
            source
          )
        end
      end
    end
  end

  def test_literal_wildcards_are_not_discarded_with_matching_interpolated_paths
    source = "render \"buttons/*_fields\"; render \"buttons/\#{kind}_fields\""

    assert_equal(
      [[], ["buttons/*_fields"]],
      ViewComponent::CacheDigest.renders_in(source, "test/template", view_paths: [])
    )
  end

  def test_existing_dynamic_partials_still_change_the_digest
    digests = %w[before after].map do |content|
      clear_digest_cache
      resolver = ActionView::FixtureResolver.new(
        "test/template.html.erb" => "<%= render @button %>",
        "buttons/_button.html.erb" => content
      )

      ActionView::Digestor.digest(
        name: "test/template",
        format: :html,
        finder: ActionView::LookupContext.new([resolver])
      )
    end

    refute_equal(*digests)
  ensure
    clear_digest_cache
  end

  def test_dynamic_partial_dependencies_are_kept_for_other_variants_formats_and_locales
    I18n.stub(:available_locales, [:en, :fr]) do
      %w[buttons/_button.html+phone.erb buttons/_button.text.erb buttons/_button.fr.html.erb].each do |path|
        view_paths = ActionView::PathSet.new([ActionView::FixtureResolver.new(path => "Button")])

        assert_equal(
          [[], ["buttons/button"]],
          ViewComponent::CacheDigest.renders_in("render @button", "test/template", view_paths: view_paths)
        )
      end
    end
  end

  def test_literal_wildcard_dependencies_are_kept_alongside_dynamic_renders
    source = "<%= render UI.button %><%= render \"buttons/\#{@kind}\" %>"
    view_paths = ActionView::PathSet.new(
      [
        ActionView::FixtureResolver.new("buttons/_button.html.erb" => "Button")
      ]
    )

    each_render_tracker do
      dependencies = ActionView::DependencyTracker.find_dependencies(
        "test/template",
        build_template(source),
        view_paths
      )
      assert_equal(
        ["buttons/button"],
        dependencies.map { |path| path.gsub(%r{/_}, "/") }.uniq
      )
      assert_empty(ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), []))
    end
  end

  def test_missing_literal_dependencies_are_kept_alongside_dynamic_renders
    sources = [
      "<%= render UI.button %><%= render \"buttons/button\" %>",
      "<%= render UI.button %><%= render(\"buttons/_button\") %>",
      "<%= render UI.button %><%= render((\"buttons/button\")) %>",
      "<%= render partial: UI.button, layout: \"buttons/button\" %>",
      "<%= render partial: UI.button, spacer_template: \"buttons/button\" %>"
    ]

    each_render_tracker do
      sources.each do |source|
        dependencies = ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])

        assert_includes(dependencies.map { |path| path.gsub(%r{/_}, "/") }, "buttons/button", source)
        components, partials = ViewComponent::CacheDigest.renders_in(
          ViewComponent::CacheDigest.compiled_source(build_template(source)),
          "test/template",
          view_paths: []
        )
        assert_empty(components)
        assert_equal(["buttons/button"], partials.map { |path| path.gsub(%r{/_}, "/") })
      end
    end
  end

  def test_explicit_dependencies_are_kept_alongside_dynamic_renders
    source = "<%# Template Dependency: buttons/button %><%= render UI.button %>"

    each_render_tracker do
      assert_equal(
        ["buttons/button"],
        ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])
      )
    end
  end

  def test_dynamic_dependencies_are_not_filtered_without_view_paths
    assert_equal(
      ["buttons/button"],
      ActionView::DependencyTracker.find_dependencies("test/template", build_template("<%= render UI.button %>"))
    )
  end

  def test_partials_inferred_from_component_renders_are_discarded
    source = <<~ERB
      <%= render ErbComponent.new(message: "a") %>
      <%= render(CacheableComponent.with_collection([])) %>
      <%= render CacheDigestNamespace::ChildComponent.new %>
      <%= render(CacheDigestNamespace::ChildComponent.with_collection([])) %>
      <%= render ::CacheDigestNamespace::ChildComponent.new %>
      <%= render "integration_examples/erb_partial" %>
    ERB

    each_render_tracker do
      dependencies = ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])

      assert_equal(
        [
          "integration_examples/erb_partial",
          "view_component/cache_digest/erb_component",
          "view_component/cache_digest/cacheable_component",
          "view_component/cache_digest/cache_digest_namespace/child_component"
        ],
        dependencies
      )
    end
  end

  def test_partials_named_like_inferred_component_partials_are_kept
    source = <<~ERB
      <%= render ErbComponent.new(message: "a") %>
      <%= render CacheDigestNamespace::ChildComponent.new %>
      <%= render "news/new" %>
      <%= render "CacheDigestNamespaces/CacheDigestNamespace" %>
    ERB

    each_render_tracker do
      dependencies = ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])

      assert_equal(
        [
          "news/new",
          "CacheDigestNamespaces/CacheDigestNamespace",
          "view_component/cache_digest/erb_component",
          "view_component/cache_digest/cache_digest_namespace/child_component"
        ],
        dependencies
      )
    end
  end

  def test_namespaced_component_renders_do_not_log_missing_templates
    resolver = ActionView::FixtureResolver.new(
      "test/_template.html.erb" => "<%= render CacheDigestNamespace::ChildComponent.new %>"
    )

    each_render_tracker do
      clear_digest_cache
      ActionView::Base.logger.stub(:error, -> (message) { flunk(message) }) do
        refute_empty(
          ActionView::Digestor.digest(
            name: "test/_template",
            format: :html,
            finder: ActionView::LookupContext.new([resolver])
          )
        )
      end
    end

  ensure
    clear_digest_cache
  end

  def test_explicit_dependencies_named_like_inferred_component_partials_are_kept
    source = <<~ERB
      <%# Template Dependency: CacheDigestNamespaces/CacheDigestNamespace %>
      <%= render CacheDigestNamespace::ChildComponent.new %>
    ERB

    each_render_tracker do
      assert_equal(
        [
          "CacheDigestNamespaces/CacheDigestNamespace",
          "view_component/cache_digest/cache_digest_namespace/child_component"
        ],
        ActionView::DependencyTracker.find_dependencies("test/template", build_template(source), [])
      )
    end
  end

  def test_unopted_component_digest_is_computable_without_registration
    with_registry({}) do
      refute_predicate(UntrackedChildComponent, :__vc_caches_output?)

      refute_empty(UntrackedChildComponent.cache_digest)
      assert_equal("UntrackedChildComponent", ViewComponent::CacheDigest.registry["custom/untracked_child"])
    end
  end

  def test_precompute_serves_digests_without_reading_source_files
    components = [CacheableParentComponent, CacheableChildComponent]
    clear_digest_cache
    expected = CacheableParentComponent.cache_digest
    clear_digest_cache

    ViewComponent::CacheDigest.precompute!(components, retain_digests: true)

    assert_equal(
      ViewComponent::CacheDigest::Resolver.instance.source_for(CacheableChildComponent),
      CacheableChildComponent.__vc_cache_digest_source
    )
    assert_predicate(CacheableChildComponent.__vc_cache_digest_source, :frozen?)

    finder = ActionView::LookupContext.new(ActionController::Base.view_paths, formats: [:html])
    assert_equal(expected, finder.digest_cache["view_component/cache_digest/cacheable_parent_component.html"])

    # Rebuilding the tree uses the stored sources rather than the files on disk.
    clear_digest_cache
    File.stub(:read, -> (*) { flunk("read a source file") }) do
      ViewComponent::CacheDigest.stub(:default_finder, -> (*) { flunk("recomputed a precompiled digest") }) do
        assert_equal(expected, CacheableParentComponent.cache_digest)
      end
    end

  ensure
    components.each do |component|
      component.__vc_cache_digest_source = nil
      component.__vc_compiler.precompiled_digests = nil
    end

    clear_digest_cache
  end

  def test_resolver_is_identified_by_class
    resolver = ViewComponent::CacheDigest::Resolver.instance

    assert_equal("ViewComponent::CacheDigest::Resolver", resolver.to_s)
    assert_equal("ViewComponent::CacheDigest::Resolver", resolver.to_path)
    assert_equal(resolver, ViewComponent::CacheDigest::Resolver.new)
  end

  def test_install_is_idempotent
    ViewComponent::CacheDigest.install!

    assert_equal(
      1,
      ActionView::Digestor.singleton_class.ancestors.count(ViewComponent::CacheDigest::DigestorLookup)
    )
  end

  def test_install_leaves_view_paths_alone
    ViewComponent::CacheDigest.install!

    assert(ActionController::Base.view_paths.all? { |path| path.is_a?(ActionView::FileSystemResolver) })
  end

  private

  def with_registry(entries)
    saved = ViewComponent::CacheDigest.registry.dup
    ViewComponent::CacheDigest.registry.replace(entries)
    yield
  ensure
    ViewComponent::CacheDigest.registry.replace(saved)
    clear_digest_cache
  end

  # `with_new_cache` compiles components against whatever is on disk, then
  # restores the previous compile cache on exit. A component compiled while its
  # template was modified is therefore still registered as compiled, and keeps
  # rendering the modified output after the file is restored. Force it back.
  def recompile(component)
    ViewComponent::CompileCache.cache.delete(component)
    component.__vc_compile(force: true)
  end

  # Every digest Action View has memoized, across all details keys.
  def digest_cache_size
    ActionView::LookupContext::DetailsKey.digest_caches.sum(&:size)
  end

  def component_dependencies_in(template)
    ViewComponent::CacheDigest.renders_in(ViewComponent::CacheDigest.compiled_source(template), "test/template").first
  end

  def build_template(source, virtual_path: "test/template", handler: ActionView::Template.handler_for_extension(:erb))
    ActionView::Template.new(
      source,
      "test template",
      handler,
      locals: [],
      format: :html,
      virtual_path: virtual_path
    )
  end

  # Run the block under both of Action View's ERB trackers.
  def each_render_tracker
    trackers = ActionView::DependencyTracker.instance_variable_get(:@trackers)
    ActionView::DependencyTracker.instance_variable_set(:@trackers, trackers.dup)

    # Rails 7.1 names the Ruby tracker `RipperTracker`.
    ruby_tracker = %i[RubyTracker RipperTracker].find { ActionView::DependencyTracker.const_defined?(_1) }

    [:ERBTracker, ruby_tracker].each do |name|
      tracker = ActionView::DependencyTracker.const_get(name)
      ActionView::DependencyTracker.register_tracker(:erb, tracker)
      yield
    end

  ensure
    ActionView::DependencyTracker.instance_variable_set(:@trackers, trackers)
  end

  def digest_of(virtual_path)
    ActionView::Digestor.digest(
      name: virtual_path,
      format: :html,
      finder: ActionView::LookupContext.new(ActionController::Base.view_paths)
    )
  end

  def with_caching
    old_value = ActionController::Base.perform_caching
    ActionController::Base.perform_caching = true
    Rails.cache.clear
    yield
  ensure
    ActionController::Base.perform_caching = old_value
    Rails.cache.clear
  end
end
