# frozen_string_literal: true

module ViewComponent
  class Template
    DEFAULT_FORMAT = :html

    # Rails 8.1 added a newline to compiled ERB output (rails/rails#53731).
    ERB_NEWLINE_RAILS_VERSION = Gem::Version.new("8.1.0.alpha")
    private_constant :ERB_NEWLINE_RAILS_VERSION

    DataWithSource = Struct.new(:format, :identifier, :short_identifier, :type)
    Artifact = Data.define(:source_path, :source, :source_line)

    attr_reader :details, :path

    delegate :virtual_path, to: :@component
    delegate :format, :variant, to: :@details

    def initialize(component:, details:, lineno: nil, path: nil)
      @component = component
      @details = details
      @lineno = lineno
      @path = path
    end

    class File < Template
      def initialize(component:, details:, path:)
        # If the template file has no format (e.g. .erb instead of .html.erb),
        # assume the default format (html).
        if details.format.nil?
          Kernel.warn("WARNING: Template format for #{path} is missing, defaulting to :html.")
          details = ActionView::TemplateDetails.new(details.locale, details.handler, DEFAULT_FORMAT, details.variant)
        end

        super
      end

      def type
        :file
      end

      # Only reuse file contents while eager loading; otherwise reflect edits.
      def source
        CompileCache.read_file(@path)
      end

      private

      # Rails 8.1 added a newline to compiled ERB output (rails/rails#53731).
      # Use -1 to compensate for correct line numbers in stack traces.
      # However, negative line numbers cause segfaults when Ruby's coverage
      # is enabled (bugs.ruby-lang.org/issues/19363). In that case, strip the
      # annotation line from compiled source instead.
      #
      # Computed at compile time rather than at initialization because both
      # coverage and annotation settings can change between the two.
      def lineno
        return 0 unless erb_newline_compensation_needed?

        # Can't use negative lineno with coverage (causes segfault on Linux).
        coverage_running? ? 0 : -1
      end

      # Strip the annotation line to maintain correct line numbers when coverage
      # is running (avoids segfault from negative lineno)
      def strip_annotation_line?
        erb_newline_compensation_needed? && coverage_running?
      end

      def compiled_source
        result = super
        result = result.partition(";").last if strip_annotation_line?
        result
      end
    end

    class Inline < Template
      attr_reader :source

      def initialize(component:, inline_template:)
        details = ActionView::TemplateDetails.new(nil, inline_template.language.to_sym, nil, nil)

        super(
          component: component,
          details: details,
          path: inline_template.path,
          lineno: inline_template.lineno
        )

        @source = inline_template.source.dup
      end

      def type
        :inline
      end

      private

      # Rails 8.1 added a newline to compiled ERB output (rails/rails#53731).
      # Subtract 1 to compensate for correct line numbers in stack traces.
      # Inline templates start at line 2+ (defined inside a class), so this
      # won't result in negative line numbers that cause segfaults with coverage.
      #
      # Computed at compile time rather than at initialization because the
      # annotation setting can change between the two.
      def lineno
        erb_newline_compensation_needed? ? super - 1 : super
      end
    end

    class InlineCall < Template
      def initialize(component:, method_name:, defined_on_self:)
        variant = method_name.to_s.include?("call_") ? method_name.to_s.sub("call_", "").to_sym : nil
        details = ActionView::TemplateDetails.new(nil, nil, nil, variant)

        super(component: component, details: details)

        @call_method_name = method_name
        @defined_on_self = defined_on_self
      end

      def type
        :inline_call
      end

      def source
        nil
      end

      def compile_to_component
        @component.define_method(safe_method_name, @component.instance_method(@call_method_name))
      end

      def precompiled_source
        <<~RUBY
          alias_method #{safe_method_name.to_sym.inspect}, #{call_method_name.inspect}
        RUBY
      end

      def safe_method_call
        <<~RUBY
          __vc_maybe_escape_html(#{super}) do
            Kernel.warn("WARNING: The \#{self.class} component rendered HTML-unsafe output. " \
                          "The output will be automatically escaped, but you may want to investigate.")
          end
        RUBY
      end

      def defined_on_self?
        @defined_on_self
      end
    end

    class Inherited < InlineCall
      delegate :source, to: :@template

      def initialize(component:, template:)
        super(component: component, method_name: template.call_method_name, defined_on_self: false)
        @details = template.details
        @path = template.path
        @template = template
      end

      def compile_to_component
        @component.define_method(safe_method_name, @component.instance_method(@template.safe_method_name))
      end

      def precompiled_source
        <<~RUBY
          alias_method #{safe_method_name.to_sym.inspect}, #{@template.safe_method_name.to_sym.inspect}
        RUBY
      end
    end

    def compile_to_component
      @component.silence_redefinition_of_method(call_method_name)

      # rubocop:disable Style/EvalWithLocation
      @component.class_eval(
        method_definition_source,
        @path,
        lineno
      )
      # rubocop:enable Style/EvalWithLocation

      @component.define_method(safe_method_name, @component.instance_method(@call_method_name))
    end

    def precompiled_artifact
      # Account for the class wrapper and silence_redefinition_of_method before the def.
      source_line = inline_call? ? 1 : lineno - 2
      source = "class ::#{@component.name}\n#{precompiled_source}\nend\n"
      Artifact.new(path || @component.identifier, source, source_line)
    end

    def precompiled_source
      [
        "silence_redefinition_of_method(#{call_method_name.inspect})",
        method_definition_source,
        "alias_method #{safe_method_name.to_sym.inspect}, #{call_method_name.inspect}"
      ].join("\n")
    end

    def method_definition_source
      <<~RUBY
        def #{call_method_name}
          #{compiled_source}
        end
      RUBY
    end

    def coverage_running?
      defined?(Coverage) && Coverage.running?
    end

    def safe_method_call
      method_name = safe_method_name
      if /\A[a-zA-Z_]\w*[!?]?\z/.match?(method_name)
        method_name
      else
        "send(#{method_name.to_sym.inspect})"
      end
    end

    def requires_compiled_superclass?
      inline_call? && !defined_on_self?
    end

    def inline_call?
      type == :inline_call
    end

    def default_format?
      format.nil? || format == DEFAULT_FORMAT
    end

    alias_method :html?, :default_format?

    def call_method_name
      @call_method_name ||= ["call", (normalized_variant_name if variant.present?), (format unless default_format?)]
        .compact
        .join(
          "_"
        )
        .to_sym
    end

    def safe_method_name
      "_#{call_method_name}_#{format}_#{@component.name.underscore.gsub("/", "__")}"
    end

    def normalized_variant_name
      variant.to_s.gsub("-", "__")
    end

    private

    attr_reader :lineno

    def erb_newline_compensation_needed?
      Rails.gem_version >= ERB_NEWLINE_RAILS_VERSION &&
        details.handler == :erb &&
        annotated?
    end

    # The newline compensated for lives inside the `<!-- BEGIN ... -->`
    # annotation, which Rails only prepends to HTML templates, and only when
    # annotations are enabled. Compensating outside those conditions shifts
    # backtraces by a line and, under coverage, strips real template source.
    def annotated?
      ActionView::Base.annotate_rendered_view_with_filenames && html?
    end

    def compiled_source
      precompiling = defined?(PrecompiledTemplateCache) && PrecompiledTemplateCache.building?
      return @compiled_source if precompiling && defined?(@compiled_source)

      handler = details.handler_class
      original_source = source
      this_source = @component.strip_trailing_whitespace? ? original_source.rstrip : original_source

      short_identifier = defined?(Rails.root) ? @path.sub("#{Rails.root}/", "") : @path
      format = self.format() || DEFAULT_FORMAT
      type = ActionView::Template::Types[format]

      compiled = handler.call(DataWithSource.new(format:, identifier: @path, short_identifier:, type:), this_source)
      CacheDigest.compiled(handler, original_source, compiled)
      @compiled_source = compiled if precompiling
      compiled
    end
  end
end
