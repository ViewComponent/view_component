# frozen_string_literal: true

require "action_view"
require "action_view/base"
require "view_component/collection"
require "view_component/cache_digest"
require "view_component/compile_cache"
require "view_component/compiler"
require "view_component/config"
require "view_component/errors"
require "view_component/cacheable"
require "view_component/inline_template"
require "view_component/preview"
require "view_component/request_details"
require "view_component/slotable"
require "view_component/template"
require "view_component/translatable"
require "view_component/with_content_helper"

module ActionView
  class OutputBuffer
    def with_buffer(buf = nil)
      new_buffer = buf || +""
      old_buffer, @raw_buffer = @raw_buffer, new_buffer
      yield
      new_buffer
    ensure
      @raw_buffer = old_buffer
    end
  end
end

module ViewComponent
  class Base
    EMPTY_OUTPUT = "".html_safe.freeze
    private_constant :EMPTY_OUTPUT

    EMPTY_RENDER_ARGS = {}.freeze
    private_constant :EMPTY_RENDER_ARGS

    class << self
      # A digest of the component's source, ancestors, and rendered dependencies.
      #
      # @param finder [ActionView::LookupContext, nil]
      # @param format [Symbol]
      #
      # @return [String]
      def cache_digest(finder: nil, format: :html)
        ViewComponent::CacheDigest.digest(
          self,
          finder: finder,
          format: format
        )
      end

      delegate(*ViewComponent::Config.defaults.keys, to: :config)

      # Returns the current config.
      #
      # @return [ActiveSupport::OrderedOptions]
      def config
        module_parents.each do |module_parent|
          next unless module_parent.respond_to?(:config)
          module_parent_config = module_parent.config.try(:view_component)
          return module_parent_config if module_parent_config
        end

        ViewComponent::Config.current
      end
    end

    include ActionView::Helpers
    include Rails.application.routes.url_helpers if defined?(Rails.application.routes)
    include ERB::Escape
    include ActiveSupport::CoreExt::ERBUtil

    include ViewComponent::InlineTemplate
    include ViewComponent::Slotable
    include ViewComponent::Translatable
    include ViewComponent::WithContentHelper

    # For CSRF authenticity tokens in forms
    delegate :form_authenticity_token, :protect_against_forgery?, :config, to: :helpers

    # HTML construction methods
    delegate :output_buffer, :lookup_context, :view_renderer, :view_flow, to: :helpers

    # For Turbo::StreamsHelper
    delegate :formats, :formats=, to: :helpers

    # For Content Security Policy nonces
    delegate :content_security_policy_nonce, to: :helpers

    # Config option that strips trailing whitespace in templates before compiling them.
    class_attribute :__vc_strip_trailing_whitespace, instance_accessor: false, instance_predicate: false, default: false

    attr_accessor :__vc_original_view_context
    attr_reader :current_template

    # Components render in their own view context. Helpers and other functionality
    # require a reference to the original Rails view context, an instance of
    # `ActionView::Base`. Use this method to set a reference to the original
    # view context. Objects that implement this method will render in the component's
    # view context, while objects that don't will render in the original view context
    # so helpers, etc work as expected.
    #
    # @param view_context [ActionView::Base] The original view context.
    #
    # @return [void]
    def set_original_view_context(view_context)
      # noop
    end

    using RequestDetails

    # Including `Rails.application.routes.url_helpers` defines an initializer that accepts (...),
    # so we have to define our own empty initializer to overwrite it.
    def initialize
    end

    # Entrypoint for rendering components.
    #
    # - `view_context`: ActionView context from calling view
    # - `block`: optional block to be captured within the view context
    #
    # Returns HTML that has been escaped by the respective template handler.
    #
    # @return [String]
    def render_in(view_context, **, &block)
      self.class.__vc_compile(raise_errors: true) unless self.class.__vc_compiled?
      __vc_check_reused_instance!

      if self.class.__vc_cache_output
        __vc_render_cached(view_context, block)
      else
        __vc_render_uncached(view_context, &block)
      end

    ensure
      @__vc_rendered = true
    end

    # Subclass components that call `super` inside their template code will cause a
    # double render if they emit the result.
    #
    # ```erb
    # <%= super %> # double-renders
    # <% super %> # doesn't double-render
    # ```
    #
    # `super` also doesn't consider the current variant. `render_parent` renders the
    # parent template considering the current variant and emits the result without
    # double-rendering.
    def render_parent
      render_parent_to_string
      nil
    end

    # Renders the parent component to a string and returns it. This method is meant
    # to be used inside custom #call methods when a string result is desired, eg.
    #
    # ```ruby
    # def call
    #   "<div>#{render_parent_to_string}</div>"
    # end
    # ```
    #
    # When rendering the parent inside an .erb template, use `#render_parent` instead.
    def render_parent_to_string
      # ensure a good starting value
      @__vc_parent_render_level ||= 0
      old_current_template = @current_template

      begin
        target_render = self.class.instance_variable_get(:@__vc_ancestor_calls)[@__vc_parent_render_level]
        @__vc_parent_render_level += 1

        unless target_render.owner.__vc_compiled?
          target_render.owner.__vc_compile(raise_errors: true)
          target_render = target_render.owner.instance_method(:render_template_for)
        end

        target_render.bind_call(self, @__vc_requested_details)
      ensure
        @__vc_parent_render_level -= 1
        @current_template = old_current_template
      end
    end

    # Optional content to be returned before the rendered template.
    #
    # @return [String]
    def output_preamble
      EMPTY_OUTPUT
    end

    # Optional content to be returned after the rendered template.
    #
    # @return [String]
    def output_postamble
      EMPTY_OUTPUT
    end

    # Called before rendering the component. Override to perform operations that
    # depend on having access to the view context, such as helpers.
    #
    # @return [void]
    def before_render
      # noop
    end

    # Called around rendering the component. Override to wrap the rendering of a
    # component in custom instrumentation, etc.
    #
    # @return [void]
    def around_render
      yield
    end

    # Override to determine whether the ViewComponent should render.
    #
    # @return [Boolean]
    def render?
      true
    end

    # Action View asks every object it renders whether it responds to
    # `render_in`. Answer directly: the `respond_to?` that components inherit
    # from `ActionView::Helpers::ControllerHelper` first scans the list of
    # methods it delegates to the controller.
    #
    # @private
    def respond_to?(method_name, include_private = false)
      method_name == :render_in || super
    end

    # Re-use original view_context if we're not rendering a component.
    #
    # As of v4, ViewComponent::Base re-uses the existing view context created
    # by ActionView, meaning the current view context and the original view
    # context are the same object. set_original_view_context is still called
    # to maintain backwards compatibility.
    #
    # @private
    def render(options = {}, args = nil, &block)
      if options.is_a?(ViewComponent::Base) || options.respond_to?(:set_original_view_context)
        options.set_original_view_context(__vc_original_view_context)

        # We assume options is a component, so there's no need to evaluate the
        # block in the view context as we do below. Components don't take
        # locals, so share an empty Hash rather than allocating one per render.
        @view_context.render(options, args || EMPTY_RENDER_ARGS, &block)
      elsif block
        __vc_original_view_context.render(options, args || {}) do
          # capture the block output in the view context of the component
          output = capture(&block)

          # Partials are rendered to their own buffer and do not append to the
          # original @output_buffer we retain a reference to in #render_in. This
          # is a problem since the block passed to us here in the #render method
          # is evaluated within the context of ViewComponent::Base, and thus
          # appends to the original @output_buffer. To avoid this, we evaluate the
          # block in the view context instead, which will append to the output buffer
          # created for the partial.
          __vc_original_view_context.capture { output }
        end
      else
        __vc_original_view_context.render(options, args || {})
      end
    end

    # Sync @output_buffer with the view context's current output buffer before
    # capturing. Form helpers create builders with @template_object pointing to
    # the component. When those builders later call capture inside a partial
    # (whose _run allocated a fresh OutputBuffer on the view context), the
    # component's stale @output_buffer would capture from the wrong buffer.
    # Temporarily switching to the view context's buffer keeps both in sync.
    #
    # @private
    def capture(...)
      old_output_buffer = @output_buffer
      @output_buffer = view_context.output_buffer if view_context
      super
    ensure
      @output_buffer = old_output_buffer
    end

    # The current controller. Use sparingly as doing so introduces coupling
    # that inhibits encapsulation & reuse, often making testing difficult.
    #
    # @return [ActionController::Base]
    def controller
      raise ControllerCalledBeforeRenderError if view_context.nil?

      @__vc_controller ||= view_context.controller
    end

    # A proxy through which to access helpers. Use sparingly as doing so introduces
    # coupling that inhibits encapsulation & reuse, often making testing difficult.
    #
    # @return [ActionView::Base]
    def helpers
      raise HelpersCalledBeforeRenderError if view_context.nil?

      # Attempt to re-use the original view_context passed to the first
      # component rendered in the rendering pipeline. This prevents the
      # instantiation of a new view_context via `controller.view_context` which
      # always returns a new instance of the view context class.
      #
      # This allows ivars to remain persisted when using the same helper via
      # `helpers` across multiple components and partials.
      @__vc_helpers ||= __vc_original_view_context || controller.view_context
    end

    if defined?(Rails.env) && (::Rails.env.development? || ::Rails.env.test?)
      # @private
      # rubocop:disable Style/MissingRespondToMissing
      def method_missing(method_name, *args)
        # rubocop:enable Style/MissingRespondToMissing
        super
        # rubocop:disable Style/RescueStandardError
      rescue => e
        # rubocop:enable Style/RescueStandardError
        e.set_backtrace(e.backtrace.tap(&:shift))
        if view_context && e.is_a?(NameError) && helpers.respond_to?(method_name)
          raise(
            e,
            <<~MESSAGE
              #{e.message}

              You may be trying to call a method provided as a view helper. Did you mean `helpers.#{method_name}`?
            MESSAGE
              .chomp
          )
        end

        raise
      end
    end

    # Exposes .virtual_path as an instance method
    #
    # @private
    def virtual_path
      self.class.virtual_path
    end

    # For caching, such as #cache_if
    # @private
    def view_cache_dependencies
      []
    end

    if defined?(Rails::VERSION) && Rails::VERSION::MAJOR == 7 && Rails::VERSION::MINOR == 1
      # Rails expects us to define `format` on all renderables,
      # but we do not know the `format` of a ViewComponent until runtime.
      def format
        nil
      end
    end

    # The current request. Use sparingly as doing so introduces coupling that
    # inhibits encapsulation & reuse, often making testing difficult.
    #
    # @return [ActionDispatch::Request]
    def request
      __vc_request
    end

    # @private
    def __vc_request
      # The current request (if present, as mailers/jobs/etc do not have a request)
      @__vc_request ||= controller.request if controller.respond_to?(:request)
    end

    # The content passed to the component instance as a block.
    #
    # @return [String]
    def content
      @__vc_content_evaluated = true
      return @__vc_content if defined?(@__vc_content)

      @__vc_content = if __vc_render_in_block_provided?
        with_captured_virtual_path(@old_virtual_path) do
          view_context.capture(self, &@__vc_render_in_block)
        end
      elsif __vc_content_set_by_with_content_defined?
        @__vc_content_set_by_with_content
      end
    end

    # Whether `content` has been passed to the component.
    #
    # @return [Boolean]
    def content?
      __vc_render_in_block_provided? || __vc_content_set_by_with_content_defined?
    end

    # @private
    # Temporarily sets the virtual path to the captured value, then restores it.
    # This ensures translations and other path-dependent code execute with the correct scope.
    def with_captured_virtual_path(captured_path)
      old_virtual_path = @view_context.instance_variable_get(:@virtual_path)
      @view_context.instance_variable_set(:@virtual_path, captured_path)
      yield
    ensure
      @view_context.instance_variable_set(:@virtual_path, old_virtual_path)
    end

    # Use the component's source digest for fragments inside its own template.
    #
    # @private
    def digest_path_from_template(template)
      component_path = self.class.virtual_path
      return super unless component_path && template.is_a?(ViewComponent::Template)

      digest = self.class.cache_digest(
        finder: lookup_context,
        format: template.format || lookup_context.formats.first || :html
      )

      digest.present? ? "#{template.virtual_path}:#{digest}" : template.virtual_path
    end

    private

    attr_reader :view_context

    def __vc_render_uncached(view_context, &block)
      old_virtual_path = view_context.instance_variable_get(:@virtual_path)
      __vc_reset_render_state!

      @view_context = view_context
      @old_virtual_path = old_virtual_path
      self.__vc_original_view_context = view_context

      @output_buffer = view_context.output_buffer

      @lookup_context = view_context.lookup_context

      # For content_for
      @view_flow = view_context.view_flow

      # For i18n
      component_virtual_path = virtual_path
      @virtual_path ||= component_virtual_path

      # Describes the inferred request constraints (locales, formats, variants)
      @__vc_requested_details = @lookup_context.vc_requested_details

      # For caching, such as #cache_if
      @current_template = nil unless defined?(@current_template)
      old_current_template = @current_template

      if block && defined?(@__vc_content_set_by_with_content)
        raise DuplicateContentError.new(self.class.name)
      end

      @__vc_content_evaluated = false
      remove_instance_variable(:@__vc_content) if defined?(@__vc_content)
      @__vc_render_in_block = block
      @view_context.instance_variable_set(:@virtual_path, component_virtual_path)

      before_render

      if render?
        value = nil

        @output_buffer.with_buffer do
          inner_rendered_template = nil
          around_rendered_template = around_render do
            inner_rendered_template = render_template_for(@__vc_requested_details).to_s
          end

          # If `around_render` returned the same object the block yielded, the inner
          # template's escaping is authoritative and we can trust the result. If the
          # user replaced/wrapped the value, re-check HTML safety to prevent
          # bypassing the escaping applied to normal `#call` return values
          # (GHSA-97jw-64cj-jc58).
          rendered_template = if around_rendered_template.equal?(inner_rendered_template)
            around_rendered_template
          else
            __vc_safe_around_render_output(around_rendered_template)
          end

          # Avoid allocating new string when output_preamble and output_postamble are blank
          value = if output_preamble.blank? && output_postamble.blank?
            rendered_template
          else
            __vc_safe_output_preamble + rendered_template + __vc_safe_output_postamble
          end
        end

        if ActionView::Base.annotate_rendered_view_with_filenames &&
            current_template.inline_call? &&
            request&.format == :html
          identifier = defined?(Rails.root) ? self.class.identifier.sub("#{Rails.root}/", "") : self.class.identifier
          value = "<!-- BEGIN #{identifier} -->".html_safe + value + "<!-- END #{identifier} -->".html_safe
        end

        value
      else
        "".html_safe
      end

    ensure
      view_context.instance_variable_set(:@virtual_path, old_virtual_path)
      @current_template = old_current_template
    end

    def __vc_render_in_block_provided?
      defined?(@view_context) && @view_context && @__vc_render_in_block
    end

    def __vc_content_set_by_with_content_defined?
      defined?(@__vc_content_set_by_with_content)
    end

    def __vc_maybe_escape_html(text)
      return text if text.html_safe?
      return text if @current_template && !@current_template.html?
      return text if text.blank?

      yield
      html_escape(text)
    end

    def __vc_safe_output_preamble
      __vc_maybe_escape_html(output_preamble) do
        Kernel.warn(
          "WARNING: The #{self.class} component was provided an HTML-unsafe preamble. The preamble will be automatically escaped, but you may want to investigate."
        )
      end
    end

    def __vc_safe_output_postamble
      __vc_maybe_escape_html(output_postamble) do
        Kernel.warn(
          "WARNING: The #{self.class} component was provided an HTML-unsafe postamble. The postamble will be automatically escaped, but you may want to investigate."
        )
      end
    end

    def __vc_safe_around_render_output(output)
      __vc_maybe_escape_html(output) do
        Kernel.warn(
          "WARNING: The #{self.class} component's around_render returned an HTML-unsafe string. The output will be automatically escaped, but you may want to investigate."
        )
      end
    end

    # Resets every render-scoped instance variable derived from the calling view
    # context so a reused instance cannot leak controller/helper/request/format
    # state from a previous render. Slot state (`@__vc_set_slots`,
    # `@__vc_content_set_by_with_content`) is intentionally preserved because it
    # is populated by callers _before_ `render_in` runs (e.g. via `with_*`
    # slot setters or `with_content`); reuse of an instance that has slot or
    # `with_content` state is guarded against separately by
    # `__vc_check_reused_instance!`.
    def __vc_reset_render_state!
      remove_instance_variable(:@__vc_controller) if defined?(@__vc_controller)
      remove_instance_variable(:@__vc_helpers) if defined?(@__vc_helpers)
      remove_instance_variable(:@__vc_request) if defined?(@__vc_request)
    end

    # Raises when a component instance is rendered more than once.
    # Reusing a component instance across renders can leak request-scoped state
    # (controller, helpers, request, view_flow, slot content, `with_content`)
    # from an earlier render into a later one. See
    # `ViewComponent::ReusedInstanceError` and GHSA-8qw7-6phv-7q6p.
    def __vc_check_reused_instance!
      return unless defined?(@__vc_rendered) && @__vc_rendered

      raise ReusedInstanceError.new(self.class.name)
    end

    # Configuration for generators.
    #
    # All options under this namespace default to `false` unless otherwise
    # stated.
    #
    # #### #sidecar
    #
    # Always generate a component with a sidecar directory:
    #
    # ```ruby
    # config.view_component.generate.sidecar = true
    # ```
    #
    # #### #stimulus_controller
    #
    # Always generate a Stimulus controller alongside the component:
    #
    # ```ruby
    # config.view_component.generate.stimulus_controller = true
    # ```
    #
    # #### `#typescript`
    #
    # Generate TypeScript files instead of JavaScript files:
    #
    # ```ruby
    # config.view_component.generate.typescript = true
    # ```
    #
    # #### #locale
    #
    # Always generate translations file alongside the component:
    #
    # ```ruby
    # config.view_component.generate.locale = true
    # ```
    #
    # #### #distinct_locale_files
    #
    # Always generate as many translations files as available locales:
    #
    # ```ruby
    # config.view_component.generate.distinct_locale_files = true
    # ```
    #
    # One file will be generated for each configured `I18n.available_locales`,
    # falling back to `[:en]` when no `available_locales` is defined.
    #
    # #### #preview
    #
    # Always generate preview alongside the component:
    #
    # ```ruby
    # config.view_component.generate.preview = true
    # ```
    #
    #  Defaults to `false`.
    #
    # #### ßparent_class
    #
    # Parent class for generated components
    #
    # ```ruby
    # config.view_component.generate.parent_class = "MyBaseComponent"
    # ```
    #
    # Defaults to nil. If this is falsy, generators will use
    # "ApplicationComponent" if defined, "ViewComponent::Base" otherwise.
    #

    class << self
      # The file path of the component Ruby file.
      #
      # @return [String]
      attr_reader :identifier

      # @private
      attr_writer :identifier

      # @private
      attr_accessor :virtual_path

      # Find sidecar files for the given extensions.
      #
      # The provided array of extensions is expected to contain
      # strings starting without the dot, example: `["erb", "haml"]`.
      #
      # For example, one might collect sidecar CSS files that need to be compiled.
      # @param extensions [Array<String>] Extensions of which to return matching sidecar files.
      def sidecar_files(extensions)
        return [] unless identifier
        return [] unless name

        # One glob per directory, filtered by extension, rather than a brace
        # pattern per extension: Dir expands braces into one directory listing
        # per extension.
        extensions = extensions.map(&:to_s)

        # view files in a directory named like the component
        directory = File.dirname(identifier)
        filename = File.basename(identifier, ".rb")
        component_name = name.demodulize.underscore

        # Add support for nested components defined in the same file.
        #
        # for example
        #
        # class MyComponent < ViewComponent::Base
        #   class MyOtherComponent < ViewComponent::Base
        #   end
        # end
        #
        # Without this, `MyOtherComponent` will not look for `my_component/my_other_component.html.erb`
        nested_component_files = if name.include?("::") && component_name != filename
          __vc_files_ending_with(extensions, "#{directory}/#{filename}/#{component_name}.*")
        else
          []
        end

        # view files in the same directory as the component
        sidecar_files = __vc_files_ending_with(extensions, "#{directory}/#{component_name}.*")

        sidecar_directory_files = __vc_files_ending_with(extensions, "#{directory}/#{component_name}/#{filename}.*")

        (sidecar_files - [identifier] + sidecar_directory_files + nested_component_files).uniq
      end

      # `sidecar_files`, looked up once per component during eager loading or a
      # digest computation: every component looks up its superclasses' templates
      # and translations too, when it compiles, loads its translations, and
      # computes its cache digest.
      #
      # @private
      def __vc_sidecar_files(extensions)
        CompileCache.sidecar_files_for(self, extensions) { sidecar_files(extensions) }
      end

      # Render a component for each element in a collection ([documentation](/guide/collections)):
      #
      # ```ruby
      # render(ProductsComponent.with_collection(@products, foo: :bar))
      # ```
      #
      # @param collection [Enumerable] A list of items to pass the ViewComponent one at a time.
      # @param spacer_component [ViewComponent::Base] Component instance to be rendered between items.
      # @param args [Arguments] Arguments to pass to the ViewComponent every time.
      def with_collection(collection, spacer_component: nil, **args)
        Collection.new(self, collection, spacer_component, args)
      end

      # @private
      def __vc_compile(raise_errors: false, force: false)
        __vc_compiler.compile(raise_errors: raise_errors, force: force)
      end

      # @private
      def inherited(child)
        # Compile so child will inherit compiled `call_*` template methods that
        # `compile` defines
        __vc_compile

        # Give the child its own personal #render_template_for to protect against the case when
        # eager loading is disabled and the parent component is rendered before the child. In
        # such a scenario, the parent will override ViewComponent::Base#render_template_for,
        # meaning it will not be called for any children and thus not compile their templates.
        if !child.method_defined?(:render_template_for, false) && !child.__vc_compiled?
          child.class_eval(
            <<~RUBY,
              def render_template_for(requested_details)
                # Force compilation here so the compiler always redefines render_template_for.
                # This is mostly a safeguard to prevent infinite recursion.
                self.class.__vc_compile(raise_errors: true, force: true)
                # .__vc_compile replaces this method; call the new one
                render_template_for(requested_details)
              end
            RUBY
            __FILE__,
            __LINE__ - 9
          )
        end

        # Derive the source location of the component Ruby file from the call stack.
        # We need to ignore `inherited` frames here as they indicate that `inherited`
        # has been re-defined by the consuming application, likely in ApplicationComponent.
        # We use `base_label` method here instead of `label` to avoid cases where the method
        # owner is included in a prefix like `ApplicationComponent.inherited`.
        child.identifier = caller_locations(1, 10).reject { |l| l.base_label == "inherited" }[0].path
        child.virtual_path = child.name&.underscore
        ViewComponent::CacheDigest.register(child)

        # Set collection parameter to the extended component
        child.with_collection_parameter(__vc_provided_collection_parameter)

        if method_defined?(:render_template_for, false)
          vc_ancestor_calls = defined?(@__vc_ancestor_calls) ? @__vc_ancestor_calls.dup : []

          vc_ancestor_calls.unshift(instance_method(:render_template_for))
          child.instance_variable_set(:@__vc_ancestor_calls, vc_ancestor_calls)
        end

        super
      end

      # @private
      def __vc_compiled?
        CompileCache.compiled?(self)
      end

      # Hook called by the compiler after a component is compiled.
      #
      # Extensions can override this class method to run logic after
      # compilation (e.g., generate helpers, register metadata, etc.).
      #
      # By default, this is a no-op.
      def after_compile
        # no-op by default
      end

      # @private
      def __vc_ensure_compiled
        __vc_compile unless __vc_compiled?
      end

      # @private
      def __vc_compiler
        @__vc_compiler ||= Compiler.new(self)
      end

      # Synthetic digest source computed at boot. Not inherited, since each
      # component's source differs.
      #
      # @private
      attr_accessor :__vc_cache_digest_source

      # @private
      def __vc_template_formats
        __vc_compiler.template_formats
      end

      # Set the parameter name used when rendering elements of a collection ([documentation](/guide/collections)):
      #
      # ```ruby
      # with_collection_parameter :item
      # ```
      #
      # @param parameter [Symbol] The parameter name used when rendering elements of a collection.
      def with_collection_parameter(parameter)
        @__vc_provided_collection_parameter = parameter
        @__vc_collection_arguments = nil
      end

      # Strips trailing whitespace from templates before compiling them.
      #
      # ```ruby
      # class MyComponent < ViewComponent::Base
      #   strip_trailing_whitespace
      # end
      # ```
      #
      # @param value [Boolean] Whether to strip newlines.
      def strip_trailing_whitespace(value = true)
        self.__vc_strip_trailing_whitespace = value
      end

      # Whether trailing whitespace will be stripped before compilation.
      #
      # @return [Boolean]
      def strip_trailing_whitespace?
        __vc_strip_trailing_whitespace
      end

      # Ensure the component initializer accepts the
      # collection parameter. By default, we don't
      # validate that the default parameter name
      # is accepted, as support for collection
      # rendering is optional.
      # @private
      def __vc_validate_collection_parameter!(validate_default: false)
        if validate_default
          return if __vc_collection_arguments[:parameter_accepted]

          raise MissingCollectionArgumentError.new(name, __vc_collection_parameter)
        end

        parameter = __vc_provided_collection_parameter
        return if __vc_collection_parameter_accepted?(parameter)

        raise MissingCollectionArgumentError.new(name, parameter)
      end

      # Ensure the component initializer doesn't define
      # invalid parameters that could override the framework's
      # methods.
      # @private
      def __vc_validate_initialization_parameters!
        return unless __vc_initialize_parameter_names.include?(:content)

        raise ReservedParameterError.new(name, :content)
      end

      # @private
      def __vc_collection_parameter
        __vc_collection_arguments[:parameter]
      end

      # @private
      def __vc_collection_counter_parameter
        __vc_collection_arguments[:counter_parameter]
      end

      # @private
      def __vc_counter_argument_present?
        __vc_collection_arguments[:counter]
      end

      # @private
      def __vc_collection_iteration_parameter
        __vc_collection_arguments[:iteration_parameter]
      end

      # @private
      def __vc_iteration_argument_present?
        __vc_collection_arguments[:iteration]
      end

      # @private
      def __vc_build_collection_arguments
        names = if respond_to?(:attribute_names)
          attribute_names.map(&:to_sym)
        else
          __vc_initialize_signatures.flat_map { |_owner, parameters| parameters.map(&:last) }
        end

        parameter = __vc_provided_collection_parameter ||
          (name && name.demodulize.underscore.chomp("_component").to_sym)
        counter_parameter = :"#{parameter}_counter"
        iteration_parameter = :"#{parameter}_iteration"

        @__vc_collection_arguments = Ractor.make_shareable(
          {
            initialize_parameter_names: names,
            parameter: parameter,
            parameter_accepted: parameter.nil? || names.include?(parameter) || __vc_splatted_keyword_argument_present?,
            counter_parameter: counter_parameter,
            counter: names.include?(counter_parameter),
            iteration_parameter: iteration_parameter,
            iteration: names.include?(iteration_parameter)
          }
        )
      end

      # @private
      def __vc_precompiled_collection_arguments
        __vc_collection_arguments
      end

      # @private
      def __vc_load_precompiled_collection_arguments(arguments)
        @__vc_collection_arguments = Ractor.make_shareable(arguments)
      end

      private

      def __vc_collection_arguments
        @__vc_collection_arguments || __vc_build_collection_arguments
      end

      def __vc_collection_parameter_accepted?(parameter)
        parameter.nil? || __vc_initialize_parameter_names.include?(parameter) || __vc_splatted_keyword_argument_present?
      end

      def __vc_splatted_keyword_argument_present?
        prepended_modules = ancestors.grep(Class).flat_map { |klass|
          klass.ancestors.take_while { |mod| mod != klass }
        }

        __vc_initialize_signatures.any? do |owner, parameters|
          parameters.any? do |type, name|
            type == :keyrest && (name != :** || !prepended_modules.include?(owner))
          end
        end
      end

      def __vc_initialize_parameter_names
        __vc_collection_arguments[:initialize_parameter_names]
      end

      def __vc_initialize_signatures
        signatures = []
        method = instance_method(:initialize)
        while method
          signatures << [method.owner, method.parameters]
          break unless method.parameters.any? { |type, _| type == :keyrest }

          method = method.super_method
        end

        signatures
      end

      def __vc_files_ending_with(extensions, pattern)
        paths = CompileCache.sidecar_files_matching(pattern)
        extensions.flat_map { |extension| paths.select { |path| path.end_with?(extension) } }
      end

      attr_reader :__vc_provided_collection_parameter
    end

    include ViewComponent::Cacheable

    ActiveSupport.run_load_hooks(:view_component, self)
  end
end
