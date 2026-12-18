# frozen_string_literal: true

require "digest"
require "fileutils"
require "pathname"
require "tempfile"

module ViewComponent
  # Loads generated template methods through Bootsnap's Ruby compile cache.
  module PrecompiledTemplateCache
    VERSION = 8

    module SourceRemapping
      def input_to_storage(_, path)
        location = PrecompiledTemplateCache.source_location(path)
        return super unless location

        file, line = location
        source = File.read(path, external_encoding: Encoding::UTF_8, internal_encoding: nil)
        RubyVM::InstructionSequence.compile(source, file, file, line, @compile_options).to_binary
      rescue SyntaxError
        Bootsnap::CompileCache::UNCOMPILABLE
      end
    end

    module LocationIndependentSourceRemapping
      include SourceRemapping

      def storage_to_output(binary, path)
        super(binary, PrecompiledTemplateCache.source_location(path)&.first || path)
      end
    end

    private_constant :SourceRemapping, :LocationIndependentSourceRemapping

    class << self
      def building?
        state[:building]
      end

      def runtime_enabled?(app = nil)
        return false unless Ractor.current == Ractor.main
        return false if building?

        app ||= Rails.application if defined?(Rails)
        cacheable_environment?(app) && bootsnap_supported?
      end

      def precompile!
        # Disable reads before Rails loads any component classes, including parents.
        state[:building] = true
        yield if block_given?

        unless cacheable_environment?(Rails.application)
          raise(
            "ViewComponent template precompilation requires eager loading and class caching " \
              "(eager_load: #{Rails.application&.config&.eager_load.inspect}, " \
              "cache_classes: #{Rails.application&.config&.cache_classes.inspect})"
          )
        end

        raise LoadError, "Bootsnap's ISeq compile cache must be enabled" unless bootsnap_supported?

        Rails.application.eager_load!
        CompileCache.eager_load do |components|
          components.each { |component| component.__vc_compiler.validate! }
          CacheDigest.precompute!(components, retain_digests: true)
          install_bootsnap_path_remapping
          entries = components.to_h { |component| [component.name, build_entry(component)] }

          write_atomically(manifest_path, Marshal.dump([manifest_version, entries]))
          prune_artifacts(entries)
        end

      ensure
        state.delete(:building)
        state.delete(:manifest)
      end

      # Resolve every artifact before installing any methods.
      def fetch(component)
        return unless component.name && runtime_enabled?

        entry = manifest&.[](component.name)
        return unless entry

        directory = artifact_directory
        artifacts = entry.fetch("artifacts").to_h do |name, (source, line)|
          path = File.join(directory, name)
          return nil unless File.file?(path)

          [path, source && [File.expand_path(source, Rails.root), line]]
        end

        paths = entry.fetch("template_paths").map { |path| File.expand_path(path, Rails.root) }
        entry.merge("template_paths" => paths, "artifacts" => artifacts)
      end

      def load(component, entry)
        artifacts = entry.fetch("artifacts")
        unless artifacts.empty?
          install_bootsnap_path_remapping
          source_paths.merge!(artifacts)
          artifacts.each_key { |path| Kernel.load(path) }
        end

        component.__vc_compiler.precompiled_digests = Ractor.make_shareable(entry.fetch("cache_digests"))
        component.__vc_load_precompiled_collection_arguments(entry.fetch("collection_arguments"))
        component.__vc_load_translations(entry["translations"])
      end

      def source_location(path)
        Ractor.current[:view_component_precompiled_templates]&.dig(:source_paths, path)
      end

      private

      def state
        Ractor.current[:view_component_precompiled_templates] ||= {}
      end

      def source_paths
        state[:source_paths] ||= {}
      end

      def cacheable_environment?(app)
        app&.config&.eager_load && app.config.cache_classes && !(defined?(Coverage) && Coverage.running?)
      end

      def bootsnap_supported?
        defined?(Bootsnap::CompileCache::ISeq) &&
          Bootsnap::CompileCache::ISeq.supported? &&
          Bootsnap::CompileCache::ISeq.cache_dir
      end

      def artifact_directory
        cache_paths[1]
      end

      def manifest_path
        cache_paths[2]
      end

      def cache_paths
        cache_dir = bootsnap_cache_dir
        paths = state[:cache_paths]
        return paths if paths&.first == cache_dir

        directory = Pathname.new("#{cache_dir}-view-component").expand_path
        state[:cache_paths] = [cache_dir, directory, directory.join("manifest")]
      end

      def bootsnap_cache_dir
        Bootsnap::CompileCache::ISeq.cache_dir
      end

      def manifest_version
        [VERSION, ViewComponent::VERSION::STRING, Rails.version, RUBY_VERSION, I18n.default_locale.to_s]
      end

      def manifest
        path = manifest_path
        cached_path, entries = state[:manifest]
        return entries if cached_path == path

        entries = read_manifest(path)
        state[:manifest] = [path, entries]
        entries
      end

      def read_manifest(path)
        version, entries = Marshal.load(File.binread(path))
        entries if version == manifest_version && entries.is_a?(Hash)
      rescue Errno::ENOENT, ArgumentError, EOFError, TypeError
        nil
      end

      def build_entry(component)
        compiler = component.__vc_compiler
        {
          "artifacts" => compiler.templates.reject(&:inline_call?).to_h { |template|
            write_artifact(template.precompiled_artifact)
          },
          "template_paths" => compiler.templates.grep(Template::File).map { |template| stored_path(template.path) },
          "collection_arguments" => component.__vc_precompiled_collection_arguments,
          "cache_digests" => compiler.precompiled_digests,
          "translations" => plain_hash(component.__vc_i18n_backend&.translations(do_init: true))
        }
      end

      # Generated sources name their class and methods, so their fingerprints are unique.
      def write_artifact(artifact)
        source = artifact.source_path && stored_path(artifact.source_path)
        name = "#{Digest::SHA256.hexdigest(Marshal.dump([source, artifact.source, artifact.source_line]))}.rb"
        path = artifact_directory.join(name)
        write_atomically(path, artifact.source)
        source_paths[path.to_s] = [File.expand_path(source, Rails.root), artifact.source_line] if source
        precompile_artifact(path)
        [name, [source, artifact.source_line]]
      end

      def precompile_artifact(path)
        unless Bootsnap::CompileCache::ISeq.precompile(path.to_s)
          raise "Bootsnap could not precompile component template #{path}"
        end
      end

      # I18n stores translations in concurrent hashes with non-serializable defaults.
      def plain_hash(value)
        case value
        when Hash
          value.to_h { |key, nested| [key, plain_hash(nested)] }
        when Array
          value.map { |nested| plain_hash(nested) }
        else
          value
        end
      end

      def stored_path(path)
        Pathname.new(path).expand_path.relative_path_from(Rails.root).to_s
      rescue ArgumentError
        path.to_s
      end

      def prune_artifacts(entries)
        keep = entries.each_value.flat_map { |entry| entry.fetch("artifacts").keys }
        directory = artifact_directory
        Dir.children(directory).each do |name|
          next unless name.end_with?(".rb") && !keep.include?(name)

          directory.join(name).delete
        end
      end

      def install_bootsnap_path_remapping
        return if state[:bootsnap_selector_installed]

        iseq = Bootsnap::CompileCache::ISeq
        if iseq.respond_to?(:compiler_selector)
          previous_selector = iseq.compiler_selector
          remapping_compiler = Class.new(iseq.const_get(:Compiler)) { prepend(LocationIndependentSourceRemapping) }.new

          iseq.compiler_selector = lambda do |path|
            if ViewComponent::PrecompiledTemplateCache.source_location(path)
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
          file.binmode
          file.write(content)
          file.flush
          file.chmod(0o666 & ~File.umask)
          File.rename(file.path, path)
        end
      end
    end
  end
end
