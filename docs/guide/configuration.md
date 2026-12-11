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

## Template caching with Bootsnap

In production with eager loading, class caching, and Bootsnap's Ruby compile cache enabled, ViewComponent automatically caches generated template methods alongside Bootsnap's cache. No configuration or separate precompile command is needed. The first boot populates the cache; subsequent boots reuse it, regenerating templates when their source changes.

To warm the cache at build time, boot the Rails application in production and deploy the resulting cache. Bootsnap's standalone `precompile` command does not boot Rails or generate component templates.
