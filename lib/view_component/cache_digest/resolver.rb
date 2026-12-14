# frozen_string_literal: true

module ViewComponent
  module CacheDigest
    # Synthesizes the templates Rails' `ActionView::Digestor` digests components from.
    #
    # Once `DependencyTracking` reports `view_component/cache_digest/foo_component`
    # as a dependency, the Digestor tries to find a template at that path. No such
    # file exists: a component's rendered output depends on its template *and* its
    # Ruby class, its sidecar files, and its superclasses.
    #
    # This resolver answers with a synthetic template whose source encodes all of
    # those inputs. The template is never compiled or rendered; the Digestor only
    # reads `#source` to hash it and to scan it for further dependencies.
    #
    # @private
    class Resolver < ActionView::Resolver
      # Extensions whose contents are hashed into the synthetic source.
      SIDECAR_EXTENSIONS = %w[yml yaml].freeze

      RELATIVE_PARTIAL_PREFIX = "view_component/relative_partial/"
      RELATIVE_DEPENDENCY = /<%# Relative Template Dependency: (\S+) %>/
      private_constant :RELATIVE_PARTIAL_PREFIX, :RELATIVE_DEPENDENCY

      # Where ViewComponent's own modules, such as the ones it includes into
      # every component, are defined.
      VIEW_COMPONENT_LIB = "#{::File.expand_path("..", __dir__)}/".freeze

      class << self
        def instance
          INSTANCE
        end
      end

      def find_templates(name, prefix, partial, details, locals = [], view_paths: ActionController::Base.view_paths)
        virtual_path = [prefix.presence, name].compact.join("/")
        component = CacheDigest.component_for(virtual_path)
        return [] unless component

        [build_template(component, virtual_path, details, view_paths)]
      end

      def to_s
        "ViewComponent::CacheDigest::Resolver"
      end

      alias_method :to_path, :to_s

      def eql?(other)
        self.class.equal?(other.class)
      end

      alias_method :==, :eql?

      # The synthetic source. Every section exists to change this string when
      # something the component renders from changes.
      #
      # @param component [Class]
      #
      # @return [String]
      def source_for(component)
        parts = []
        templates = template_sources(component)

        # Safety net: this template should never be rendered, only digested.
        parts << "<% raise ViewComponent::CacheDigestTemplateError.new(#{component.name.inspect}) %>"

        # Content hashes of the Ruby files and sidecar files backing the
        # component, its component superclasses, and the modules they include.
        # Hashing rather than inlining keeps the source small and avoids
        # embedding Ruby that a tracker might misread as a render call.
        source_files(component).each do |path|
          parts << "<%# Resolved Dependency: #{path} #{file_digest(path)} %>"
        end

        # Everything the component renders: `# Template Dependency:`
        # declarations, the components its slots are declared with, and the
        # components and partials referenced from its templates, in any
        # language, and from its Ruby. Emitted as declarations so the Digestor
        # resolves them as tree nodes without trackers having to find them in
        # the template sources, where they'd also infer partials from component
        # renders.
        dependencies(component, templates).each do |dependency|
          parts <<
            if dependency.start_with?(RELATIVE_PARTIAL_PREFIX)
              "<%# Relative Template Dependency: #{dependency.delete_prefix(RELATIVE_PARTIAL_PREFIX)} %>"
            else
              "<%# Template Dependency: #{dependency} %>"
            end
        end

        # Content hashes of the templates, including inline ones.
        templates.each do |source, _extension|
          parts << "<%# Template Digest: #{ActiveSupport::Digest.hexdigest(source)} %>"
        end

        parts.join("\n")
      end

      def precompiled_source_paths(component)
        paths = component_source_paths(component).dup
        virtual_path = CacheDigest.virtual_path_for(component)
        return paths unless virtual_path

        # Rails already deduplicates nodes in `seen`, including circular renders.
        # Synthetic templates represent components, not files on disk.
        component.__vc_template_formats.each do |format|
          finder = ActionView::LookupContext.new(
            ActionController::Base.view_paths,
            formats: [format],
            locale: I18n.available_locales,
            variants: :any
          )
          seen = {}
          ActionView::Digestor.tree(virtual_path, finder, false, seen)
          seen.each_value do |node|
            next unless node.template
            next if node.name == virtual_path

            if (dependency = CacheDigest.component_for(node.name))
              paths.concat(component_source_paths(dependency))
            elsif ::File.file?(node.template.identifier)
              paths << node.template.identifier
            end
          end
        end

        paths.uniq
      end

      private

      def component_source_paths(component)
        CacheDigest.memoize([:component_source_paths, component]) do
          paths = source_files(component)
          component_ancestors(component).each do |ancestor|
            paths.concat(ancestor.__vc_sidecar_files(ActionView::Template::Handlers.extensions))
            paths.concat(sidecar_directories_for(ancestor))
          end

          paths.uniq
        end
      end

      def sidecar_directories_for(component)
        return [] unless component.identifier

        directory = ::File.dirname(component.identifier)
        filename = ::File.basename(component.identifier, ".rb")
        name = component.name.demodulize.underscore

        directories = [directory, ::File.join(directory, name)]
        directories << ::File.join(directory, filename) if component.name.include?("::") && name != filename
        directories.select { |path| ::File.directory?(path) }
      end

      def build_template(component, virtual_path, details, view_paths)
        source = component.__vc_cache_digest_source || source_for(component)
        ActionView::Template.new(
          resolve_relative_dependencies(source, view_paths),
          "view_component cache digest for #{component.name}",
          ActionView::Template.handler_for_extension(:erb),
          locals: [],
          format: Array(details[:formats]).first || :html,
          virtual_path: virtual_path
        )
      end

      # A relative render uses the calling controller's prefixes. Track all
      # matching partials so precomputed sources work for every controller.
      def resolve_relative_dependencies(source, view_paths)
        return source unless source.include?("Relative Template Dependency:")

        paths = view_paths.flat_map(&:all_template_paths).uniq
        source.gsub(RELATIVE_DEPENDENCY) do
          name = Regexp.last_match(1)
          matches = paths
            .filter_map do |path|
              path.to_s if path.partial? && ::File.fnmatch?(name.delete_prefix("_"), path.name)
            end
            .sort
          matches = [name] if matches.empty?
          matches.map { |path| "<%# Template Dependency: #{path} %>" }.join("\n")
        end
      end

      # The component and any component superclasses, nearest first. Including
      # ancestors means editing `ApplicationComponent` invalidates every
      # component that inherits from it.
      def component_ancestors(component)
        ancestors = []
        until component == ViewComponent::Base
          ancestors << component
          component = component.superclass
        end

        ancestors
      end

      # Modules the component and its component superclasses include, such as
      # a module of helpers that render other components. Modules included
      # into `ViewComponent::Base` and above are left out, as superclasses
      # are, and so are the modules ViewComponent adds to every component.
      #
      # @return [Array<String>] the files the modules are defined in
      def module_files(component)
        component
          .ancestors
          .take_while { |ancestor| ancestor != ViewComponent::Base }
          .filter_map { |ancestor|
            next if ancestor.is_a?(Class) || ancestor.name.nil?

            begin
              path, _line = Object.const_source_location(ancestor.name)
            rescue NameError
              next
            end

            path unless path.nil? || path.start_with?(VIEW_COMPONENT_LIB)
          }
          .uniq
      end

      def source_files(component)
        sidecars = component_ancestors(component).flat_map { |ancestor|
          ancestor.__vc_sidecar_files(SIDECAR_EXTENSIONS)
        }
        (ruby_files(component) + sidecars).uniq.select { |path| ::File.exist?(path) }
      end

      def ruby_files(component)
        CacheDigest.memoize([:ruby_files, component]) do
          component_ancestors(component)
            .map(&:identifier)
            .concat(module_files(component))
            .compact
            .uniq
            .select { |path| ::File.exist?(path) }
        end
      end

      # Sidecar template files plus inline templates, which live in the Ruby
      # file and so are invisible to Action View's trackers.
      #
      # @return [Array<Array(String, String, Class)>] source, extension, and defining component
      def template_sources(component)
        component_ancestors(component)
          .flat_map do |ancestor|
            sources = ancestor.__vc_sidecar_files(ActionView::Template::Handlers.extensions).filter_map do |path|
              [CompileCache.read_file(path), ::File.extname(path).delete_prefix("."), ancestor] if ::File.exist?(path)
            end

            inline_template = ancestor.__vc_inline_template
            sources << [inline_template.source, inline_template.language.to_s, ancestor] if inline_template

            sources
          end
          .uniq
      end

      def explicit_dependencies(sources)
        sources
          .flat_map { |source|
            # A cheap check first: most sources declare nothing, and the
            # pattern is slow to scan for in sources with many comments.
            next [] unless source.include?("Template Dependency:")

            declared = source.scan(CacheDigest::EXPLICIT_DEPENDENCY).flatten

            # Component class names are translated to the path they're digested
            # under; anything else is a template path already.
            CacheDigest.explicit_component_dependencies(source).each do |name, virtual_path|
              declared = declared - [name] + [virtual_path]
            end

            declared
          }
          .uniq
      end

      # Everything but the component and its superclasses, which a component
      # references in its own source but are digested as part of it already.
      def dependencies(component, templates)
        virtual_path = "#{RELATIVE_PARTIAL_PREFIX}template"
        ruby = ruby_sources(component)
        own_paths = component_ancestors(component).filter_map { |ancestor| CacheDigest.virtual_path_for(ancestor) }

        dependencies = explicit_dependencies(ruby + templates.map(&:first)) |
          ruby.flat_map { |source| ruby_dependencies(source, virtual_path) } |
          CacheDigest.slot_renders_of(component) |
          templates.flat_map { |source, extension, owner|
            template_dependencies(owner, source, extension, virtual_path)
          }

        dependencies - own_paths
      end

      # Components and partials rendered from Ruby, such as a `#call` method.
      def ruby_dependencies(source, virtual_path)
        CacheDigest.renders_in(source, virtual_path, view_paths: ActionController::Base.view_paths).flatten
      end

      def template_dependencies(component, source, extension, virtual_path)
        handler = ActionView::Template.handler_for_extension(extension)
        return [] unless CacheDigest.template_dependencies?(source, handler)

        template = ActionView::Template.new(
          source,
          "view_component cache digest for #{component.name}",
          handler,
          locals: [],
          format: nil,
          virtual_path: virtual_path
        )
        CacheDigest
          .renders_in(
            CacheDigest.compiled_source(template),
            virtual_path,
            view_paths: ActionController::Base.view_paths,
            nesting: [component]
          )
          .flatten
      end

      # Components loaded from encrypted files, as some commercial gems ship
      # them, have binary identifiers that can't be scanned. They're still
      # hashed by `file_digest`.
      def ruby_sources(component)
        ruby_files(component).filter_map { |path|
          source = CompileCache.read_file(path)
          source if source.valid_encoding?
        }
      end

      def file_digest(path)
        CacheDigest.memoize([:file_digest, path]) do
          # Reuse source reads unless text mode can transcode or translate newlines.
          source = if ::File::ALT_SEPARATOR.nil? &&
              (Encoding.default_internal.nil? || Encoding.default_internal == Encoding.default_external)
            CompileCache.read_file(path)
          else
            ::File.binread(path)
          end

          ActiveSupport::Digest.hexdigest(source)
        end
      end

      # Built once at load time rather than memoized, so no class-level state
      # is written after boot. Unless sources were precomputed at boot, the
      # resolver reads from disk on every call so it can't go stale when a
      # component changes.
      INSTANCE = new
    end
  end
end
