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

Run this task at build time with eager loading, class caching, and Bootsnap's Ruby compile cache enabled:

```sh
RAILS_ENV=production bundle exec rake view_component:precompile
```

Deploy the resulting Bootsnap cache, including ViewComponent's generated Ruby files stored alongside it. No ViewComponent configuration is needed. Production boots load valid precompiled templates automatically under the same conditions. Missing or stale artifacts use the existing template compilation path without writing new artifacts.
