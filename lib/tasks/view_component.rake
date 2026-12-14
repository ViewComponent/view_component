# frozen_string_literal: true

namespace(:view_component) do
  desc("Generate and Bootsnap-precompile component template methods")
  task(:precompile) do
    require "view_component/precompiled_template_cache"

    ViewComponent::PrecompiledTemplateCache.precompile! do
      # Preserve the app's eager-load setting instead of Rails' rake_eager_load default.
      Rails.application.require_environment!
    end
  end
end
