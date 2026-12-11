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

## Precompiling component templates with Bootsnap

Run this task at build time to precompile component templates for a production app with eager loading, class caching, and Bootsnap's Ruby compile cache enabled:

```sh
RAILS_ENV=production bundle exec rake view_component:precompile
```

Deploy `tmp/view_component` alongside your Bootsnap cache. ViewComponent uses the generated templates automatically under the same conditions and compiles them normally if the artifacts are missing or stale.
