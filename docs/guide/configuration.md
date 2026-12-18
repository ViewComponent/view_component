---
layout: default
title: Configuration
parent: How-to guide
---

# Configuration

To configure ViewComponent, set options in `config/ENVIRONMENT.rb`:

```ruby
MyApplication.configure do
  config.view_component.instrumentation_enabled = true
  config.view_component.generate.path = "app/custom_components"
  config.view_component.previews.controller = "MyPreviewController"
end
```

For a list of available options, see [/api](/api#configuration).

## Precompiling templates with Bootsnap

Run this task at build time in an environment with eager loading, class caching, and Bootsnap's Ruby compile cache enabled:

```sh
RAILS_ENV=production bundle exec rake view_component:precompile
```

The task validates compilable components and precomputes template methods, cache digests, template paths, and translations. Precompiled artifacts work in any Rails environment with eager loading and class caching enabled. No ViewComponent configuration is needed.

Deploy the Bootsnap cache and manifest with the same immutable application build that created them. ViewComponent checks manifest compatibility and required artifact files, falling back to normal compilation if an artifact is missing. It doesn't check component sources against the manifest, so regenerate the cache for every build rather than reusing it across builds.
