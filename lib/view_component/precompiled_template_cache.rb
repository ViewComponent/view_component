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

        directory = artifact_directory.join(Digest::SHA256.hexdigest(component.name), fingerprint(component, templates))
        artifacts = (0..templates.length).map { |index| directory.join("#{index}.rb") }
        unless artifacts.all?(&:file?)
          component.__vc_compiler.precompiled_artifacts.each_with_index do |(_, source), index|
            path = artifacts[index]
            write_atomically(path, wrap_source(component, source)) unless path.file?
          end
        end

        artifacts.each_with_index do |path, index|
          source_path = (index == templates.length) ? component.identifier : templates[index].path
          source_path ||= component.identifier
          source_line = if index == templates.length || templates[index].inline_call?
            1
          else
            templates[index].send(:lineno) - 2
          end

          register_source_path(path, source_path, source_line)
        end

        install_bootsnap_path_remapping
        artifacts.each { |path| require path.to_s }
        true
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
          File.rename(file.path, path)
        end
      end
    end
  end
end
