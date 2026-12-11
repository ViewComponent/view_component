# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "pathname"
require "tempfile"

module ViewComponent
  # Creates Ruby files for Bootsnap to precompile and loads them in production.
  module PrecompiledTemplateCache
    MANIFEST_VERSION = 1
    MANIFEST_FILE = "manifest.json"

    class << self
      def runtime_enabled?(app = nil)
        app ||= Rails.application if defined?(Rails)
        app &&
          defined?(Rails.env) &&
          Rails.env.production? &&
          app.config.eager_load &&
          app.config.cache_classes &&
          !coverage_running? &&
          app.config.view_component.precompiled_templates_dir.present?
      end

      def install!(app = Rails.application)
        return unless runtime_enabled?(app)
        return unless bootsnap_supported?

        @directory = directory_for(app)
        @manifest = read_manifest
        install_bootsnap_path_remapping
      end

      def load(component, templates)
        return false unless runtime_enabled?
        return false unless bootsnap_supported?

        install! unless @manifest

        component_cache = @manifest.dig("components", component.name)
        return false unless component_cache
        return false unless component_cache["fingerprint"] == fingerprint(component, templates)
        return false unless component_cache["artifacts"].length == templates.length + 1

        artifacts = component_cache["artifacts"]
        artifacts.each_with_index do |relative_path, index|
          source_path = (index == templates.length) ? component.identifier : templates[index].path
          source_path ||= component.identifier
          source_line = if index == templates.length || templates[index].inline_call?
            1
          else
            templates[index].send(:lineno) - 2
          end
          register_source_path(relative_path, source_path, source_line)
        end

        install_bootsnap_path_remapping
        artifacts.each { |relative_path| require @directory.join(relative_path).to_s }
        true
      end

      def precompile!
        app = Rails.application
        raise "ViewComponent template precompilation requires production eager loading and class caching" unless runtime_enabled?(app)
        raise LoadError, "Bootsnap's ISeq compile cache must be enabled" unless bootsnap_supported?

        @directory = directory_for(app)
        components = ViewComponent::Base.descendants.reject(&:anonymous?)
        components.each(&:__vc_compile)

        manifest = {"version" => MANIFEST_VERSION, "components" => {}}
        source_paths = {}
        components.each do |component|
          next unless component.__vc_compiled?

          compiler = component.__vc_compiler
          artifacts = compiler.precompiled_artifacts.each_with_index.map do |(source_path, source, source_line), index|
            relative_path = artifact_path(component, index)
            path = @directory.join(relative_path)
            write_atomically(path, wrap_source(component, source))
            source_paths[relative_path] = [source_path || component.identifier, source_line || 1]
            relative_path
          end

          manifest["components"][component.name] = {
            "fingerprint" => fingerprint(component, compiler.send(:templates)),
            "artifacts" => artifacts
          }
        end

        write_atomically(@directory.join(MANIFEST_FILE), JSON.generate(manifest))
        @manifest = manifest
        @source_paths = {}
        source_paths.each { |relative_path, (source_path, source_line)| register_source_path(relative_path, source_path, source_line) }
        install_bootsnap_path_remapping

        source_paths.each_key do |relative_path|
          Bootsnap::CompileCache::ISeq.precompile(@directory.join(relative_path).to_s)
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
              MANIFEST_VERSION,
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
        @source_paths&.dig(File.expand_path(path), 0)
      end

      def source_line_for(path)
        @source_paths&.dig(File.expand_path(path), 1)
      end

      private

      def bootsnap_supported?
        defined?(Bootsnap::CompileCache::ISeq) &&
          Bootsnap::CompileCache::ISeq.supported? &&
          Bootsnap::CompileCache::ISeq.cache_dir
      end

      def coverage_running?
        defined?(Coverage) && Coverage.running?
      end

      def read_manifest
        path = @directory.join(MANIFEST_FILE)
        return {"components" => {}} unless path.file?

        manifest = JSON.parse(path.read)
        raise "Unsupported ViewComponent precompiled template manifest" unless manifest["version"] == MANIFEST_VERSION

        manifest
      end

      def artifact_path(component, index)
        name = Digest::SHA256.hexdigest(component.name)
        File.join(name, "#{index}.rb")
      end

      def wrap_source(component, source)
        <<~RUBY
          class ::#{component.name}
            #{source}
          end
        RUBY
      end

      def register_source_path(relative_path, source_path, source_line)
        @source_paths ||= {}
        return unless source_path

        @source_paths[File.expand_path(@directory.join(relative_path))] = [File.expand_path(source_path), source_line]
      end

      def directory_for(app)
        path = Pathname.new(app.config.view_component.precompiled_templates_dir)
        path.absolute? ? path : app.root.join(path)
      end

      def relative_path(path)
        return unless path

        root = "#{Rails.root}#{File::SEPARATOR}"
        path.start_with?(root) ? path.delete_prefix(root) : path
      end

      def install_bootsnap_path_remapping
        return if @bootsnap_selector_installed

        iseq = Bootsnap::CompileCache::ISeq
        if iseq.respond_to?(:compiler_selector)
          previous_selector = iseq.compiler_selector
          remapping = Module.new do
            define_method(:input_to_storage) do |_, path|
              source_path = ViewComponent::PrecompiledTemplateCache.source_path_for(path)
              if source_path
                source = File.read(path, external_encoding: Encoding::UTF_8, internal_encoding: nil)
                source_line = ViewComponent::PrecompiledTemplateCache.source_line_for(path)
                if @compile_options
                  RubyVM::InstructionSequence.compile(
                    source.force_encoding(Encoding.default_external),
                    source_path,
                    source_path,
                    source_line,
                    @compile_options
                  ).to_binary
                else
                  RubyVM::InstructionSequence.compile(
                    source.force_encoding(Encoding.default_external),
                    source_path,
                    source_path,
                    source_line
                  ).to_binary
                end
              else
                super
              end
            rescue SyntaxError
              Bootsnap::CompileCache::UNCOMPILABLE
            end

            define_method(:storage_to_output) do |binary, path|
              source_path = ViewComponent::PrecompiledTemplateCache.source_path_for(path)
              super(binary, source_path || path)
            end
          end
          remapping_compiler = Class.new(iseq.const_get(:Compiler)) { prepend(remapping) }.new

          iseq.compiler_selector = lambda do |path|
            if ViewComponent::PrecompiledTemplateCache.source_path_for(path)
              remapping_compiler
            else
              previous_selector&.call(path) || iseq.default_compiler
            end
          end
        else
          remapping = Module.new do
            define_method(:input_to_storage) do |_, path|
              source_path = ViewComponent::PrecompiledTemplateCache.source_path_for(path)
              if source_path
                source = File.read(path, external_encoding: Encoding::UTF_8, internal_encoding: nil)
                source_line = ViewComponent::PrecompiledTemplateCache.source_line_for(path)
                RubyVM::InstructionSequence.compile(source, source_path, source_path, source_line).to_binary
              else
                super
              end
            rescue SyntaxError
              Bootsnap::CompileCache::UNCOMPILABLE
            end
          end
          iseq.singleton_class.prepend(remapping)
        end
        @bootsnap_selector_installed = true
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
