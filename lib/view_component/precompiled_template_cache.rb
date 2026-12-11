# frozen_string_literal: true

require "digest"
require "fileutils"
require "pathname"
require "tempfile"

module ViewComponent
  # Loads generated template methods through Bootsnap's Ruby compile cache.
  module PrecompiledTemplateCache
    CACHE_VERSION = 2

    module SourceRemapping
      def input_to_storage(_, path)
        source_path = PrecompiledTemplateCache.source_path_for(path)
        return super unless source_path

        source = File.read(path, external_encoding: Encoding::UTF_8, internal_encoding: nil)
        source_line = PrecompiledTemplateCache.source_line_for(path)
        RubyVM::InstructionSequence.compile(source, source_path, source_path, source_line, @compile_options).to_binary
      rescue SyntaxError
        Bootsnap::CompileCache::UNCOMPILABLE
      end
    end

    module LocationIndependentSourceRemapping
      include SourceRemapping

      def storage_to_output(binary, path)
        super(binary, PrecompiledTemplateCache.source_path_for(path) || path)
      end
    end

    private_constant :SourceRemapping, :LocationIndependentSourceRemapping

    class << self
      def runtime_enabled?(app = nil)
        return false unless Ractor.current == Ractor.main

        app ||= Rails.application if defined?(Rails)
        production_cacheable?(app) && bootsnap_supported?
      end

      def load(component, templates)
        return false unless runtime_enabled?
        return false unless component.name

        artifacts = artifact_paths(component, templates)
        return false unless artifacts.all?(&:file?)

        register_source_paths(component, templates, artifacts)
        install_bootsnap_path_remapping
        artifacts.each { |path| require path.to_s }
        true
      end

      def precompile!
        unless production_cacheable?(Rails.application)
          raise "ViewComponent template precompilation requires production eager loading and class caching"
        end

        raise LoadError, "Bootsnap's ISeq compile cache must be enabled" unless bootsnap_supported?

        components = ViewComponent::Base.descendants.reject(&:anonymous?)
        components.each(&:__vc_compile)

        components.each do |component|
          next unless component.__vc_compiled?

          compiler = component.__vc_compiler
          templates = compiler.send(:templates)
          artifacts = artifact_paths(component, templates)
          compiler.precompiled_artifacts.each_with_index do |(_, source), index|
            write_atomically(artifacts[index], wrap_source(component, source))
          end

          register_source_paths(component, templates, artifacts)
          install_bootsnap_path_remapping
          artifacts.each do |path|
            unless Bootsnap::CompileCache::ISeq.precompile(path.to_s)
              raise "Bootsnap could not precompile component template #{path}"
            end
          end
        end
      end

      def fingerprint(component, templates)
        component_sources = component
          .ancestors
          .take_while { |ancestor| ancestor != ViewComponent::Base }
          .filter_map do |ancestor|
            path = ancestor.respond_to?(:identifier) ? ancestor.identifier : nil
            source = (path && File.file?(path)) ? File.binread(path) : nil
            [ancestor.name, source]
          end

        template_sources = templates.map do |template|
          [
            relative_path(template.path),
            template.details.locale,
            template.details.handler_class&.class&.name,
            template.format,
            template.variant,
            template.source
          ]
        end

        Digest::SHA256.hexdigest(
          Marshal.dump(
            [
              CACHE_VERSION,
              ViewComponent::VERSION::STRING,
              Rails.version,
              RUBY_VERSION,
              component.name,
              component_sources,
              template_sources,
              component.strip_trailing_whitespace?,
              ActionView::Base.annotate_rendered_view_with_filenames,
              coverage_running?
            ]
          )
        )
      end

      def source_path_for(path)
        source_mapping_for(path)&.first
      end

      def source_line_for(path)
        source_mapping_for(path)&.last
      end

      private

      def production_cacheable?(app)
        app &&
          defined?(Rails.env) &&
          Rails.env.production? &&
          app.config.eager_load &&
          app.config.cache_classes &&
          !coverage_running?
      end

      def state
        Ractor.current[:view_component_precompiled_templates] ||= {}
      end

      def source_mapping_for(path)
        Ractor.current[:view_component_precompiled_templates]&.dig(:source_paths, File.expand_path(path))
      end

      def bootsnap_supported?
        defined?(Bootsnap::CompileCache::ISeq) &&
          Bootsnap::CompileCache::ISeq.supported? &&
          Bootsnap::CompileCache::ISeq.cache_dir
      end

      def coverage_running?
        defined?(Coverage) && Coverage.running?
      end

      def artifact_directory
        Pathname.new("#{Bootsnap::CompileCache::ISeq.cache_dir}-view-component").expand_path
      end

      def artifact_paths(component, templates)
        directory = artifact_directory.join(Digest::SHA256.hexdigest(component.name), fingerprint(component, templates))
        (0..templates.length).map { |index| directory.join("#{index}.rb") }
      end

      def wrap_source(component, source)
        <<~RUBY
          class ::#{component.name}
            #{source}
          end
        RUBY
      end

      def register_source_path(path, source_path, source_line)
        return unless source_path

        source_paths = state[:source_paths] ||= {}
        source_paths[File.expand_path(path)] = [
          File.expand_path(source_path),
          source_line
        ]
      end

      def register_source_paths(component, templates, artifacts)
        artifacts.each_with_index do |path, index|
          template = templates[index]
          source_path = template&.path || component.identifier
          source_line = (template && !template.inline_call?) ? template.send(:lineno) - 2 : 1
          register_source_path(path, source_path, source_line)
        end
      end

      def relative_path(path)
        return unless path

        root = "#{Rails.root}#{File::SEPARATOR}"
        path.start_with?(root) ? path.delete_prefix(root) : path
      end

      def install_bootsnap_path_remapping
        return if state[:bootsnap_selector_installed]

        iseq = Bootsnap::CompileCache::ISeq
        if iseq.respond_to?(:compiler_selector)
          previous_selector = iseq.compiler_selector
          remapping_compiler = Class.new(iseq.const_get(:Compiler)) { prepend(LocationIndependentSourceRemapping) }.new

          iseq.compiler_selector = lambda do |path|
            if ViewComponent::PrecompiledTemplateCache.source_path_for(path)
              remapping_compiler
            else
              previous_selector&.call(path) || iseq.default_compiler
            end
          end
        else
          iseq.singleton_class.prepend(SourceRemapping)
        end

        state[:bootsnap_selector_installed] = true
      end

      def write_atomically(path, content)
        FileUtils.mkdir_p(path.dirname)
        Tempfile.create([".view-component-", ".tmp"], path.dirname) do |file|
          file.write(content)
          file.flush
          file.chmod(0o666 & ~File.umask)
          File.rename(file.path, path)
        end
      end
    end
  end
end
