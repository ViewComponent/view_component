# frozen_string_literal: true

module ViewComponent
  class Compiler
    # Compiler development mode. Can be either:
    # * true (a blocking mode which ensures thread safety when redefining the `call` method for components,
    #                default in Rails development and test mode)
    # * false(a non-blocking mode, default in Rails production mode)
    class_attribute :__vc_development_mode, default: false

    def initialize(component)
      @component = component
      @lock = Mutex.new
    end

    def compiled?
      CompileCache.compiled?(@component)
    end

    def compile(raise_errors: false, force: false)
      return if compiled? && !force
      return if @component == ViewComponent::Base

      @lock.synchronize do
        # this check is duplicated so that concurrent compile calls can still
        # early exit
        return if compiled? && !force

        reset_templates

        gather_templates

        if (self.class.__vc_development_mode || !@component.superclass.__vc_compiled?) &&
            @templates.any?(&:requires_compiled_superclass?)
          @component.superclass.__vc_compile(raise_errors: raise_errors)
          @templates = nil
          gather_templates
        end

        if template_errors.present?
          raise TemplateError.new(template_errors) if raise_errors

          # this return is load bearing, and prevents the component from being considered "compiled?"
          return false
        end

        precompiled = !force &&
          defined?(PrecompiledTemplateCache) &&
          PrecompiledTemplateCache.load(@component, @templates)

        @component.__vc_build_collection_arguments

        if raise_errors
          @component.__vc_validate_initialization_parameters!
          @component.__vc_validate_collection_parameter!
        end

        if precompiled
          update_descendant_render_template_calls
        else
          define_render_template_for
        end

        @component.__vc_cache_output = @component.__vc_caches_output?

        @component.__vc_register_default_slots
        @component.__vc_build_i18n_backend

        CompileCache.register(@component)

        @component.after_compile
      end
    end

    def precompiled_artifacts
      @templates.map do |template|
        source_line = template.inline_call? ? 1 : template.send(:lineno) - 2
        [template.path || @component.identifier, template.precompiled_source, source_line]
      end <<
        [@component.identifier, precompiled_render_template_source]
    end

    # @param requested_details [ActionView::TemplateDetails::Requested] i.e. locales, formats, variants
    #
    # @return all matching compiled templates, in priority order based on the requested details from LookupContext
    def find_templates_for(requested_details)
      filtered_templates = @templates.select do |template|
        template.details.matches?(requested_details)
      end

      if filtered_templates.count > 1
        filtered_templates.sort_by! do |template|
          template.details.sort_key_for(requested_details)
        end
      end

      filtered_templates
    end

    def template_index(template)
      @templates.index(template)
    end

    # Formats the component has templates for. Inline templates and `#call`
    # methods have no format of their own and render as HTML.
    #
    # @return [Array<Symbol>]
    def template_formats
      gather_templates.map { |template| template.format || Template::DEFAULT_FORMAT }.uniq
    end

    # @private
    def templates_for_call(method_name)
      gather_templates.select { |template| template.call_method_name == method_name }
    end

    private

    attr_reader :templates

    def reset_templates
      @templates&.each do |template|
        next if template.inline_call?

        call_method = template.call_method_name
        safe_method = template.safe_method_name
        next unless @component.method_defined?(call_method, false) && @component.method_defined?(safe_method, false)
        next unless @component.instance_method(call_method) == @component.instance_method(safe_method)

        @component.remove_method(call_method)
      end

      @templates = nil
      @_template_errors = nil
    end

    def define_render_template_for
      @templates.each do |template|
        template.compile_to_component
      end

      @component.silence_redefinition_of_method(:render_template_for)

      # Keep template references local to this method's owner, including when
      # render_parent invokes it on an instance of a descendant component.
      methods = Module.new
      @templates.each_with_index { |template, index| methods.const_set(:"TEMPLATE_#{index}", template) }

      if @templates.one?
        template = @templates.first
        body = <<~RUBY
          @current_template = TEMPLATE_0
          #{template.safe_method_call}
        RUBY
      else
        methods.const_set(:COMPILER, self)
        calls = @templates
          .each_with_index
          .map do |template, index|
            "when TEMPLATE_#{index}\n#{template.safe_method_call}"
          end
          .join("\n")
        body = <<~RUBY
          @current_template = COMPILER.find_templates_for(details).first
          case @current_template
          #{calls}
          else
            raise ViewComponent::MissingTemplateError.new(self.class.name, @lookup_context)
          end
        RUBY
      end

      methods.module_eval(
        <<~RUBY,
          def render_template_for(details)
            #{body}
          end
        RUBY
        __FILE__,
        __LINE__ - 5
      )
      @component.define_method(:render_template_for, methods.instance_method(:render_template_for))

      update_descendant_render_template_calls
    end

    def update_descendant_render_template_calls
      # Descendants retain these unbound methods for render_parent.
      render_method = @component.instance_method(:render_template_for)
      @component.descendants.each do |descendant|
        ancestor_calls = descendant.instance_variable_get(:@__vc_ancestor_calls)
        ancestor_calls&.map! { |call| (call.owner == @component) ? render_method : call }
      end
    end

    def precompiled_render_template_source
      compiler = "::#{@component.name}.__vc_compiler"

      if @templates.one?
        template = @templates.first
        body = <<~RUBY
          @current_template = #{compiler}.find_templates_for(details).first
          #{template.safe_method_call}
        RUBY
      else
        calls = @templates
          .each_with_index
          .map do |template, index|
            "when #{index}\n#{template.safe_method_call}"
          end
          .join("\n")

        body = <<~RUBY
          @current_template = #{compiler}.find_templates_for(details).first
          case #{compiler}.template_index(@current_template)
          #{calls}
          else
            raise ViewComponent::MissingTemplateError.new(self.class.name, @lookup_context)
          end
        RUBY
      end

      <<~RUBY
        silence_redefinition_of_method(:render_template_for)
        def render_template_for(details)
          #{body}
        end
      RUBY
    end

    def template_errors
      return [] if @templates.one?

      @_template_errors ||= begin
        errors = []

        errors << "Couldn't find a template file or inline render method for #{@component}." if @templates.empty?

        @templates
          .map { |template| [template.variant, template.format] }
          .tally
          .select { |_, count| count > 1 }
          .each do |tally|
            variant, this_format = tally.first

            variant_string = " for variant `#{variant}`" if variant.present?

            errors << "More than one #{this_format.upcase} template found#{variant_string} for #{@component}. "
          end

        default_template_types = @templates.each_with_object(Set.new) do |template, memo|
          next if template.variant

          memo << :template_file if !template.inline_call?
          memo << :inline_render if template.inline_call? && template.defined_on_self?

          memo
        end

        if default_template_types.length > 1
          errors <<
            "Template file and inline render method found for #{@component}. " \
              "There can only be a template file or inline render method per component."
        end

        # If a template has inline calls, they can conflict with template files the component may use
        # to render. This attempts to catch and raise that issue before run time. For example,
        # `def render_mobile` would conflict with a sidecar template of `component.html+mobile.erb`
        duplicate_template_file_and_inline_call_variants = @templates.reject(&:inline_call?).map(&:variant) &
          @templates.select { _1.inline_call? && _1.defined_on_self? }.map(&:variant)

        unless duplicate_template_file_and_inline_call_variants.empty?
          count = duplicate_template_file_and_inline_call_variants.count

          errors <<
            "Template #{"file".pluralize(count)} and inline render #{"method".pluralize(count)} " \
              "found for #{"variant".pluralize(count)} " \
              "#{duplicate_template_file_and_inline_call_variants.map { |v| "'#{v}'" }.to_sentence} " \
              "in #{@component}. There can only be a template file or inline render method per variant."
        end

        @templates
          .select(&:variant)
          .each_with_object(Hash.new { |h, k| h[k] = Set.new }) do |template, memo|
            memo[template.normalized_variant_name] << template.variant
            memo
          end
          .each do |_, variant_names|
            next unless variant_names.length > 1

            errors <<
              "Colliding templates #{variant_names.sort.map { |v| "'#{v}'" }.to_sentence} found in #{@component}."
          end

        errors
      end
    end

    def gather_templates
      @templates ||= if @component.__vc_inline_template.present?
        [
          Template::Inline.new(
            component: @component,
            inline_template: @component.__vc_inline_template
          )
        ]
      else
        path_parser = CompileCache.path_parser
        templates = @component
          .__vc_sidecar_files(
            ActionView::Template::Handlers.extensions
          )
          .map do |path|
            details = path_parser.parse(path).details
            Template::File.new(component: @component, path: path, details: details)
          end

        component_instance_methods_on_self = @component.instance_methods(false)

        (@component.ancestors.take_while { |ancestor| ancestor != ViewComponent::Base } - @component.included_modules)
          .flat_map { |ancestor| ancestor.instance_methods(false).grep(/^call(_|$)/) }
          .uniq
          .each do |method_name|
            unless component_instance_methods_on_self.include?(method_name)
              owner = @component.instance_method(method_name).owner
              inherited = owner.respond_to?(:__vc_compiler) ? owner.__vc_compiler.templates_for_call(method_name) : []
              if inherited.any?
                # A format and a variant can share a public call_* alias.
                inherited.each do |template|
                  if templates.any? do |own|
                      own.variant == template.variant &&
                        (own.format || Template::DEFAULT_FORMAT) == (template.format || Template::DEFAULT_FORMAT)
                    end

                    next
                  end

                  templates << Template::Inherited.new(component: @component, template: template)
                end

                next
              end
            end

            templates <<
              Template::InlineCall.new(
                component: @component,
                method_name: method_name,
                defined_on_self: component_instance_methods_on_self.include?(method_name)
              )
          end

        templates
      end
    end
  end
end
