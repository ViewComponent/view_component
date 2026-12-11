# frozen_string_literal: true

namespace(:view_component) do
  desc("Generate and Bootsnap-precompile component template methods")
  task(precompile: :environment) do
    require "view_component/precompiled_template_cache"

    ViewComponent::PrecompiledTemplateCache.precompile!
  end
end
