# frozen_string_literal: true

require "digest"
require "fileutils"
require "pathname"
require "tempfile"

module ViewComponent
  # Loads generated template methods through Bootsnap's Ruby compile cache.
  module PrecompiledTemplateCache
    VERSION = 6
    ARTIFACT_PATH = %r{\A\h{64}/\h{64}/\d+\.rb\z}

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
          entries = CacheDigest.memoizing do
            components.to_h { |component| [component.name, build_entry(component)] }
          end

          write_atomically(manifest_path, Marshal.dump([manifest_version, entries]))
          prune_artifacts(entries)
        end

      ensure
        state.delete(:building)
        state.delete(:manifest)
      end

      # Resolve all paths and check every input before installing any methods.
      def fetch(component)
        return unless component.name && runtime_enabled?

        entry = manifest&.[](component.name)
        return unless valid_entry?(entry) && sources_current?(entry.fetch("sources"))

        artifacts = resolve_artifacts(entry.fetch("artifacts"))
        return unless artifacts

        paths = entry.fetch("template_paths").map { |path| File.expand_path(path, Rails.root) }
        entry.merge("template_paths" => paths, "artifacts" => artifacts)
      end

      def load(component, entry)
        install_bootsnap_path_remapping
        entry.fetch("artifacts").each do |path, location|
          source_paths[path] = location
          require path

        end

        component.__vc_compiler.precompiled_digests = Ractor.make_shareable(entry.fetch("cache_digests"))
        component.instance_variable_set(
          :@__vc_collection_arguments,
          Ractor.make_shareable(entry.fetch("collection_arguments"))
        )
        component.__vc_apply_precompiled_default_slots(entry.fetch("default_slots"))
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
        Pathname.new("#{Bootsnap::CompileCache::ISeq.cache_dir}-view-component").expand_path
      end

      def manifest_path
        artifact_directory.join("manifest")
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

      def valid_entry?(entry)
        entry.is_a?(Hash) &&
          entry["collection_arguments"].is_a?(Hash) &&
          entry["default_slots"].is_a?(Hash) &&
          entry["cache_digests"].is_a?(Hash) &&
          entry["template_paths"].is_a?(Array) &&
          entry["template_paths"].all?(String) &&
          entry["sources"].is_a?(Hash) &&
          entry["artifacts"].is_a?(Hash) &&
          !entry["artifacts"].empty?
      end

      def resolve_artifacts(artifacts)
        resolved = artifacts.map { |relative, metadata| resolve_artifact(relative, metadata) }
        return unless resolved.all?

        resolved.to_h
      end

      def resolve_artifact(relative, metadata)
        return unless relative.is_a?(String) && ARTIFACT_PATH.match?(relative)
        return unless metadata.is_a?(Array) && metadata.size == 3

        source, line, expected = metadata
        return unless source.nil? || source.is_a?(String)
        return unless line.is_a?(Integer) && expected.is_a?(Array)

        path = File.join(artifact_directory, relative)
        return unless snapshot(path) == expected

        [path, source && [File.expand_path(source, Rails.root), line]]
      end

      def build_entry(component)
        compiler = component.__vc_compiler
        directory = Digest::SHA256.hexdigest(component.name)
        artifacts = compiler.templates.each_with_index.to_h do |template, index|
          write_artifact(directory, index, template.precompiled_artifact)
        end

        {
          "artifacts" => artifacts,
          "template_paths" => compiler.templates.grep(Template::File).map { |template| stored_path(template.path) },
          "collection_arguments" => component.instance_variable_get(:@__vc_collection_arguments),
          "default_slots" => component.registered_slots.transform_values { |config| config[:default_method] },
          "cache_digests" => compiler.precompiled_digests,
          "translations" => plain_hash(component.__vc_i18n_backend&.translations(do_init: true)),
          "sources" => source_snapshots(component)
        }
      end

      def write_artifact(directory, index, artifact)
        source = artifact.source_path && stored_path(artifact.source_path)
        fingerprint = Digest::SHA256.hexdigest(Marshal.dump([source, artifact.source, artifact.source_line]))
        relative = "#{directory}/#{fingerprint}/#{index}.rb"
        path = artifact_directory.join(relative)
        write_atomically(path, artifact.source)
        source_paths[path.to_s] = [File.expand_path(source, Rails.root), artifact.source_line] if source
        precompile_artifact(path)
        [relative, [source, artifact.source_line, snapshot(path)]]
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

      def source_snapshots(component)
        CacheDigest::Resolver.instance.precompiled_source_paths(component).to_h do |path|
          CacheDigest.memoize([:source_snapshot, path]) { [stored_path(path), snapshot(path)] }
        end
      end

      def snapshot(path)
        stat = File.stat(path)
        [stat.file? ? stat.size : nil, stat.mtime.to_r, stat.ctime.to_r]
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      end

      def sources_current?(sources)
        sources.all? do |path, expected|
          path.is_a?(String) && expected && snapshot(File.expand_path(path, Rails.root)) == expected
        end
      end

      def prune_artifacts(entries)
        keep = entries.values.flat_map { |entry| entry.fetch("artifacts").keys }.to_set
        directory = artifact_directory
        Dir.glob("**/*", base: directory).reverse_each do |relative|
          path = directory.join(relative)
          if path.directory?
            path.rmdir if path.empty?
          elsif relative.end_with?(".rb") && !keep.include?(relative)
            path.delete
          end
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
