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

Deploy the Bootsnap cache and manifest with the application build that created them. The task validates compilable components and precomputes template methods, cache digests, template paths, and translations. Precompiled artifacts work in any Rails environment with eager loading and class caching enabled. If a source file or generated artifact changes, ViewComponent ignores the manifest and compiles normally. No ViewComponent configuration is needed.
