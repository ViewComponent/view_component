# frozen_string_literal: true

require "bundler/setup"
require "bootsnap"

Bootsnap.setup(
  cache_dir: ENV.fetch("BOOTSNAP_CACHE_DIR"),
  development_mode: false,
  load_path_cache: false,
  readonly: !ARGV.first.start_with?("build")
)

require "rails"
require "action_controller/railtie"
require "view_component"
require "json"

class BootsnapSandbox < Rails::Application
  config.root = Dir.pwd
  config.eager_load = true
  config.rake_eager_load = false
  config.cache_classes = true
  config.secret_key_base = "bootsnap-sandbox"
  config.logger = Logger.new(nil)
end

cache_dir = "#{Bootsnap::CompileCache::ISeq.cache_dir}-view-component"

if ARGV.first.start_with?("build")
  BootsnapSandbox.load_tasks
  if ARGV.first == "build_after_environment"
    Rake::Task["environment"].invoke
    Rails.application.config.eager_load = true
  end

  Rake::Task["view_component:precompile"].invoke
  puts(File.join(cache_dir, "manifest"))
else
  hits = []
  Bootsnap.instrumentation = -> (event, path) do
    hits << path if event == :hit && path.start_with?("#{cache_dir}/")
  end

  BootsnapSandbox.require_environment!

  template = GreetingComponent.__vc_compiler.templates.first
  email_call = GreetingComponent.new(item: "World").send(:_call_email__greeting_component)
  location = GreetingComponent.instance_method(template.call_method_name).source_location
  if ARGV.first == "boot_recompile"
    ViewComponent::CompileCache.invalidate_class!(GreetingComponent)
    GreetingComponent.__vc_compile
    location = GreetingComponent.instance_method(template.call_method_name).source_location
  end

  puts(
    JSON.generate(
      rendered: ActionController::Base.render(GreetingComponent.new(item: "World")).strip,
      email_call: email_call,
      digest: GreetingComponent.cache_digest,
      collection: GreetingComponent.__vc_collection_parameter,
      location: location,
      hits: hits.size
    )
  )
end
