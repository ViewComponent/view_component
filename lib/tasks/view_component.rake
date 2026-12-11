# frozen_string_literal: true

namespace(:view_component) do
  desc("Generate and Bootsnap-precompile component template methods")
  task(:precompile) do
    # Boot with the app's normal eager-load setting, not Rails' rake_eager_load default.
    Rails.application.require_environment!
    require "view_component/precompiled_template_cache"

    ViewComponent::PrecompiledTemplateCache.precompile!
  end
end
