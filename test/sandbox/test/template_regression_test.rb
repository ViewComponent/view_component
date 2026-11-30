# frozen_string_literal: true

require "test_helper"
require "tmpdir"

module TemplateRegressionFixtures
end

class TemplateRegressionTest < ViewComponent::TestCase
  def test_sidecar_template_overrides_inherited_call_for_every_format
    with_component_files(
      "parent_component.rb" => <<~RUBY,
        class TemplateRegressionFixtures::ParentComponent < ViewComponent::Base
          def call = tag.div("parent call")
        end
      RUBY
          "child_component.rb" => "class TemplateRegressionFixtures::ChildComponent < TemplateRegressionFixtures::ParentComponent; end",
      "child_component.html.erb" => "child template",
      "grandchild_component.rb" => "class TemplateRegressionFixtures::GrandchildComponent < TemplateRegressionFixtures::ChildComponent; end"
    ) do
      context = vc_test_controller.view_context

      2.times do
        [TemplateRegressionFixtures::ChildComponent, TemplateRegressionFixtures::GrandchildComponent].each do |
            component
          |
          [:turbo_stream, :html, :xml].each do |format|
            context.lookup_context.formats = [format]
            assert_includes(component.new.render_in(context), "child template")
          end
        end

        ViewComponent::CompileCache.invalidate!
        TemplateRegressionFixtures::ParentComponent.__vc_compile
      end
    end
  end

  def test_ordered_format_fallbacks_do_not_share_output_cache
    with_component_files(
      "formats_component.rb" => <<~RUBY,
        class TemplateRegressionFixtures::FormatsComponent < ViewComponent::Base
          cache_on :identity
          def identity = "same"
        end
      RUBY
          "formats_component.html.erb" => "HTML fallback",
      "formats_component.html+json.erb" => "HTML JSON variant",
      "formats_component.json.erb" => "{\"format\":\"JSON fallback\"}"
    ) do
      with_caching do
        context = vc_test_controller.view_context
        context.lookup_context.formats = [:xml, :html, :json]
        assert_includes(TemplateRegressionFixtures::FormatsComponent.new.render_in(context), "HTML fallback")

        context.lookup_context.formats = [:xml, :json, :html]
        assert_includes(TemplateRegressionFixtures::FormatsComponent.new.render_in(context), "JSON fallback")

        context.lookup_context.formats = [:html, :json]
        assert_includes(TemplateRegressionFixtures::FormatsComponent.new.render_in(context), "HTML fallback")

        context.lookup_context.formats = [:html]
        context.lookup_context.variants = [:json]
        assert_includes(TemplateRegressionFixtures::FormatsComponent.new.render_in(context), "HTML JSON variant")
      end
    end
  end

  def test_inherited_template_digest_tracks_its_defining_class
    with_component_files(
      "parent_component.rb" => "class TemplateRegressionFixtures::ParentComponent < ViewComponent::Base; end",
      "parent_component.html.erb" => "<%= render BadgeComponent.new %>",
      "parent_component/badge_component.rb" => "class TemplateRegressionFixtures::ParentComponent::BadgeComponent < ViewComponent::Base; end",
      "parent_component/badge_component.html.erb" => "parent badge",
      "child_component.rb" => "class TemplateRegressionFixtures::ChildComponent < TemplateRegressionFixtures::ParentComponent; end",
      "child_component/badge_component.rb" => "class TemplateRegressionFixtures::ChildComponent::BadgeComponent < ViewComponent::Base; end",
      "child_component/badge_component.html.erb" => "shadowed child badge"
    ) do |directory|
      component = TemplateRegressionFixtures::ChildComponent
      assert_includes(component.new.render_in(vc_test_controller.view_context), "parent badge")
      before = component.cache_digest

      File.write(File.join(directory, "parent_component/badge_component.html.erb"), "changed parent badge")
      ViewComponent::CompileCache.invalidate!
      clear_digest_cache

      assert_includes(component.new.render_in(vc_test_controller.view_context), "changed parent badge")
      refute_equal(before, component.cache_digest)
    end
  end

  def test_relative_partial_edits_change_component_digest
    with_component_files(
      "relative_partial_component.rb" => <<~RUBY,
        class TemplateRegressionFixtures::RelativePartialComponent < ViewComponent::Base
          def call
            render "heading"
          end
        end
      RUBY
          "views/examples/_heading.html.erb" => "original partial"
    ) do |directory|
      vc_test_controller.prepend_view_path(File.join(directory, "views"))
      context = vc_test_controller.view_context
      context.lookup_context.prefixes = ["examples"]
      component = TemplateRegressionFixtures::RelativePartialComponent
      assert_includes(component.new.render_in(context), "original partial")
      before = component.cache_digest(finder: ActionView::LookupContext.new(context.lookup_context.view_paths))

      File.write(File.join(directory, "views/examples/_heading.html.erb"), "changed partial")
      context.lookup_context.view_paths.each(&:clear_cache)
      clear_digest_cache

      assert_includes(component.new.render_in(context), "changed partial")
      refute_equal(
        before,
        component.cache_digest(finder: ActionView::LookupContext.new(context.lookup_context.view_paths))
      )
    end
  end

  def test_variant_named_after_a_format_uses_its_own_template
    with_component_files(
      "format_variant_component.rb" => "class TemplateRegressionFixtures::FormatVariantComponent < ViewComponent::Base; end",
      "format_variant_component.html.erb" => "default HTML",
      "format_variant_component.html+text.erb" => "<strong>HTML text variant</strong>",
      "format_variant_component.text.erb" => "plain text format",
      "inherited_format_variant_component.rb" => "class TemplateRegressionFixtures::InheritedFormatVariantComponent < TemplateRegressionFixtures::FormatVariantComponent; end"
    ) do
      [TemplateRegressionFixtures::FormatVariantComponent, TemplateRegressionFixtures::InheritedFormatVariantComponent].each do |
          component
        |
        context = vc_test_controller.view_context
        context.lookup_context.variants = []
        context.lookup_context.formats = [:text]
        assert_includes(component.new.render_in(context), "plain text format")

        context.lookup_context.formats = [:html]
        assert_includes(component.new.render_in(context), "default HTML")
        context.lookup_context.variants = [:text]
        assert_includes(component.new.render_in(context), "HTML text variant")

        ViewComponent::CompileCache.invalidate!
        assert_includes(component.new.render_in(context), "HTML text variant")
      end
    end
  end

  def test_precomputed_sources_track_relative_template_partials_in_every_directory
    with_component_files(
      "relative_template_component.rb" => "class TemplateRegressionFixtures::RelativeTemplateComponent < ViewComponent::Base; end",
      "relative_template_component.html.erb" => "<%= render \"heading\" %>",
      "views/first/_heading.html.erb" => "first partial",
      "views/second/_heading.html.erb" => "second partial",
      "views/examples/page.html.erb" => "<%= render TemplateRegressionFixtures::RelativeTemplateComponent.new %>"
    ) do |directory|
      component = TemplateRegressionFixtures::RelativeTemplateComponent
      component.__vc_cache_digest_source = ViewComponent::CacheDigest::Resolver.instance.source_for(component).freeze
      vc_test_controller.prepend_view_path(File.join(directory, "views"))
      context = vc_test_controller.view_context

      %w[first second].each do |prefix|
        context.lookup_context.prefixes = [prefix]
        assert_includes(component.new.render_in(context), "#{prefix} partial")
        before = ActionView::Digestor.digest(
          name: "examples/page",
          format: :html,
          finder: ActionView::LookupContext.new(context.lookup_context.view_paths)
        )

        File.write(File.join(directory, "views/#{prefix}/_heading.html.erb"), "changed #{prefix} partial")
        context.lookup_context.view_paths.each(&:clear_cache)
        clear_digest_cache

        assert_includes(component.new.render_in(context), "changed #{prefix} partial")
        after = ActionView::Digestor.digest(
          name: "examples/page",
          format: :html,
          finder: ActionView::LookupContext.new(context.lookup_context.view_paths)
        )
        refute_equal(before, after)
      end
    end
  end

  def test_render_parent_preserves_child_fragment_cache_identity
    with_component_files(
      "fragment_parent_component.rb" => "class TemplateRegressionFixtures::FragmentParentComponent < ViewComponent::Base; end",
      "fragment_parent_component.html.erb" => "<% cache \"shared-child-fragment\" do %><p><%= self.class.name %></p><% end %>",
      "first_child_component.rb" => "class TemplateRegressionFixtures::FirstChildComponent < TemplateRegressionFixtures::FragmentParentComponent; end",
      "first_child_component.html.erb" => "<% render_parent %><% cache \"shared-child-fragment\" do %><strong>first child</strong><% end %>",
      "second_child_component.rb" => "class TemplateRegressionFixtures::SecondChildComponent < TemplateRegressionFixtures::FragmentParentComponent; end",
      "second_child_component.html.erb" => "<% render_parent %><% cache \"shared-child-fragment\" do %><strong>second child</strong><% end %>"
    ) do
      with_caching do
        context = vc_test_controller.view_context
        first = TemplateRegressionFixtures::FirstChildComponent.new.render_in(context)
        assert_includes(first, "first child")
        assert_includes(first, "FirstChildComponent")

        second = TemplateRegressionFixtures::SecondChildComponent.new.render_in(context)
        assert_includes(second, "second child")
        assert_includes(second, "SecondChildComponent")
        refute_includes(second, "FirstChildComponent")
      end
    end
  end

  def test_precomputation_does_not_log_unresolvable_interpolated_helper_dependencies
    with_component_files(
      "interpolated_helper.rb" => <<~'RUBY',
        module TemplateRegressionFixtures::InterpolatedHelper
          def nested_fields(path, association)
            render("#{path}/#{association}_fields")
          end
        end
      RUBY
          "base_component.rb" => <<~RUBY,
        class TemplateRegressionFixtures::BaseComponent < ViewComponent::Base
          include TemplateRegressionFixtures::InterpolatedHelper
        end
      RUBY
          "greeting_component.rb" => "class TemplateRegressionFixtures::GreetingComponent < TemplateRegressionFixtures::BaseComponent; end",
      "greeting_component.html.erb" => "<p>Hello</p>",
      "control_component.rb" => "class TemplateRegressionFixtures::ControlComponent < ViewComponent::Base; end",
      "control_component.html.erb" => "<%= render TemplateRegressionFixtures::GreetingComponent.new %>"
    ) do
      components = [TemplateRegressionFixtures::GreetingComponent, TemplateRegressionFixtures::ControlComponent]
      components.each(&:__vc_compile)

      ActionView::Digestor.logger.stub(:error, -> (message) { flunk(message) }) do
        ViewComponent::CacheDigest.precompute!(components)
      end

      refute_includes(components.first.__vc_cache_digest_source, "*/*_fields")
      assert_includes(
        components.last.__vc_cache_digest_source,
        ViewComponent::CacheDigest.virtual_path_for(components.first)
      )
    end
  end

  def test_supported_interpolated_partial_edits_change_component_digest
    parser = ViewComponent::CacheDigest::RENDER_PARSER.new("test/template", "render \"buttons/\#{kind}\"")
    unless parser.render_calls.any? { |path| path.gsub(%r{/_}, "/") == "buttons/*" }
      skip("Action View's render parser does not support interpolated directory wildcards")
    end

    with_component_files(
      "wildcard_component.rb" => "class TemplateRegressionFixtures::WildcardComponent < ViewComponent::Base; end",
      "wildcard_component.html.erb" => "<%= render \"buttons/\#{kind}\" %>",
      "views/buttons/_button.html.erb" => "original partial"
    ) do |directory|
      component = TemplateRegressionFixtures::WildcardComponent
      component.__vc_cache_digest_source = ViewComponent::CacheDigest::Resolver.instance.source_for(component).freeze
      resolver = ActionView::FileSystemResolver.new(File.join(directory, "views"))
      before = component.cache_digest(finder: ActionView::LookupContext.new([resolver]))

      File.write(File.join(directory, "views/buttons/_button.html.erb"), "changed partial")
      resolver.clear_cache
      clear_digest_cache

      refute_equal(before, component.cache_digest(finder: ActionView::LookupContext.new([resolver])))
    end
  end

  def test_view_fragments_track_components_assigned_to_locals
    with_component_files(
      "leaf_component.rb" => "class TemplateRegressionFixtures::LeafComponent < ViewComponent::Base; end",
      "leaf_component.html.erb" => "Before leaf edit",
      "views/examples/page.html.erb" => <<~ERB,
        <% cache "local-component" do %>
          <% child = TemplateRegressionFixtures::LeafComponent.new %>
          <%= render child %>
        <% end %>
      ERB
          "views/examples/direct.html.erb" => <<~ERB
        <% cache "direct-component" do %>
          <%= render TemplateRegressionFixtures::LeafComponent.new %>
        <% end %>
      ERB
    ) do |directory|
      with_caching do
        vc_test_controller.prepend_view_path(File.join(directory, "views"))
        context = vc_test_controller.view_context
        assert_includes(context.render(template: "examples/page"), "Before leaf edit")
        assert_includes(context.render(template: "examples/direct"), "Before leaf edit")

        File.write(File.join(directory, "leaf_component.html.erb"), "After leaf edit")
        ViewComponent::CompileCache.invalidate!
        clear_digest_cache
        context = context.class.new(
          ActionView::LookupContext.new(context.lookup_context.view_paths),
          {},
          vc_test_controller
        )

        assert_includes(context.render(template: "examples/direct"), "After leaf edit")
        assert_includes(context.render(template: "examples/page"), "After leaf edit")
      end
    end
  end

  def test_output_cache_distinguishes_relative_partial_prefixes
    with_component_files(
      "relative_component.rb" => <<~RUBY,
        class TemplateRegressionFixtures::RelativeComponent < ViewComponent::Base
          cache_on :identity
          def identity = "same"
          def call = render("heading")
        end
      RUBY
          "views/first/_heading.html.erb" => "First controller heading",
      "views/second/_heading.html.erb" => "Second controller heading"
    ) do |directory|
      with_caching do
        vc_test_controller.prepend_view_path(File.join(directory, "views"))
        context = vc_test_controller.view_context
        context.lookup_context.prefixes = ["first"]
        assert_includes(
          TemplateRegressionFixtures::RelativeComponent.new.render_in(context),
          "First controller heading"
        )

        context = context.class.new(
          ActionView::LookupContext.new(context.lookup_context.view_paths),
          {},
          vc_test_controller
        )
        context.lookup_context.prefixes = ["second"]
        assert_includes(
          TemplateRegressionFixtures::RelativeComponent.new.render_in(context),
          "Second controller heading"
        )
      end
    end
  end

  def test_helper_calls_track_components_in_output_and_view_fragment_caches
    with_component_files(
      "leaf_component.rb" => "class TemplateRegressionFixtures::LeafComponent < ViewComponent::Base; end",
      "leaf_component.html.erb" => "Before leaf edit",
      "helper_component.rb" => <<~RUBY,
        class TemplateRegressionFixtures::HelperComponent < ViewComponent::Base
          cache_on :identity
          def identity = "helper"
        end
      RUBY
          "helper_component.html.erb" => "<%= helpers.embed(TemplateRegressionFixtures::LeafComponent.new) %>",
      "views/examples/page.html.erb" => <<~ERB
        <% cache "helper-component" do %>
          <%= embed(TemplateRegressionFixtures::LeafComponent.new) %>
        <% end %>
      ERB
    ) do |directory|
      with_caching do
        vc_test_controller.prepend_view_path(File.join(directory, "views"))
        context = vc_test_controller.view_context
        context.define_singleton_method(:embed) { |component| render(component) }
        assert_includes(TemplateRegressionFixtures::HelperComponent.new.render_in(context), "Before leaf edit")
        assert_includes(context.render(template: "examples/page"), "Before leaf edit")

        File.write(File.join(directory, "leaf_component.html.erb"), "After leaf edit")
        ViewComponent::CompileCache.invalidate!
        context.lookup_context.view_paths.each(&:clear_cache)
        clear_digest_cache
        context = context.class.new(
          ActionView::LookupContext.new(context.lookup_context.view_paths),
          {},
          vc_test_controller
        )
        context.define_singleton_method(:embed) { |component| render(component) }

        assert_includes(TemplateRegressionFixtures::LeafComponent.new.render_in(context), "After leaf edit")
        assert_includes(TemplateRegressionFixtures::HelperComponent.new.render_in(context), "After leaf edit")
        assert_includes(context.render(template: "examples/page"), "After leaf edit")
      end
    end
  end

  def test_explicit_digest_format_selects_matching_partial_dependencies
    old_paths = ActionController::Base.view_paths
    with_component_files(
      "json_component.rb" => "class TemplateRegressionFixtures::JsonComponent < ViewComponent::Base; end",
      "json_component.json.erb" => "<%= render \"examples/data\" %>",
      "views/examples/_data.html.erb" => "HTML data",
      "views/examples/_data.json.erb" => "{\"value\":\"before\"}"
    ) do |directory|
      ActionController::Base.prepend_view_path(File.join(directory, "views"))
      component = TemplateRegressionFixtures::JsonComponent
      before = component.cache_digest(format: :json)

      File.write(File.join(directory, "views/examples/_data.json.erb"), "{\"value\":\"after\"}")
      clear_digest_cache

      refute_equal(before, component.cache_digest(format: :json))
    end

  ensure
    ActionController::Base.view_paths = old_paths
    # Process the view-path reload here, rather than blocking a system-test
    # server on this thread's test executor.
    Rails.application.reloader.reload!
  end

  private

  def with_component_files(files)
    Dir.mktmpdir do |directory|
      files.each do |name, source|
        path = File.join(directory, name)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, source)
      end

      files.each_key { |name| load(File.join(directory, name)) if name.end_with?(".rb") }
      clear_digest_cache
      yield directory
    end

  ensure
    TemplateRegressionFixtures.constants(false).each { |name| TemplateRegressionFixtures.send(:remove_const, name) }
    ViewComponent::CompileCache.invalidate!
    clear_digest_cache
  end

  def with_caching
    old_store = Rails.cache
    old_controller_store = vc_test_controller.cache_store
    old_caching = ActionController::Base.perform_caching
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    vc_test_controller.cache_store = Rails.cache
    ActionController::Base.perform_caching = true
    yield
  ensure
    Rails.cache = old_store
    vc_test_controller.cache_store = old_controller_store
    ActionController::Base.perform_caching = old_caching
  end
end
