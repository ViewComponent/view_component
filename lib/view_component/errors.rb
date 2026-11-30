module ViewComponent
  class BaseError < StandardError
    def initialize
      super(self.class::MESSAGE)
    end
  end

  class DuplicateSlotContentError < StandardError
    MESSAGE = "It looks like a block was provided after calling `with_content` on COMPONENT, " \
      "which means that ViewComponent doesn't know which content to use.\n\n" \
      "To fix this issue, use either `with_content` or a block."
      .freeze

    def initialize(klass_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s))
    end
  end

  class TemplateError < StandardError
    def initialize(errors, templates = nil)
      message = errors.join("\n")

      super(message)
    end
  end

  class MultipleInlineTemplatesError < BaseError
    MESSAGE = "Inline templates can only be defined once per-component.".freeze
  end

  class MissingPreviewTemplateError < StandardError
    MESSAGE = "A preview template for example EXAMPLE doesn't exist.\n\n" \
      "To fix this issue, create a template for the example."
      .freeze

    def initialize(example)
      super(MESSAGE.gsub("EXAMPLE", example))
    end
  end

  class MissingTemplateError < StandardError
    MESSAGE = "No templates for COMPONENT match the request DETAIL.\n\n" \
      "To fix this issue, provide a suitable template."
      .freeze

    def initialize(component, request_detail)
      detail = {
        locale: request_detail.locale,
        formats: request_detail.formats,
        variants: request_detail.variants,
        handlers: request_detail.handlers
      }
      super(MESSAGE.gsub("COMPONENT", component).gsub("DETAIL", detail.inspect))
    end
  end

  class DuplicateContentError < StandardError
    MESSAGE = "It looks like a block was provided after calling `with_content` on COMPONENT, " \
      "which means that ViewComponent doesn't know which content to use.\n\n" \
      "To fix this issue, use either `with_content` or a block."
      .freeze

    def initialize(klass_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s))
    end
  end

  class MissingCollectionArgumentError < StandardError
    MESSAGE = "The initializer for COMPONENT doesn't accept the parameter `PARAMETER`, " \
      "which is required to render it as a collection.\n\n" \
      "To fix this issue, update the initializer to accept `PARAMETER`.\n\n" \
      "See [the collections docs](https://viewcomponent.org/guide/collections.html) for more information on rendering collections."
      .freeze

    def initialize(klass_name, parameter)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("PARAMETER", parameter.to_s))
    end
  end

  class ReservedParameterError < StandardError
    MESSAGE = "COMPONENT initializer can't accept the parameter `PARAMETER`, as it will override a " \
      "public ViewComponent method. To fix this issue, rename the parameter."
      .freeze

    def initialize(klass_name, parameter)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("PARAMETER", parameter.to_s))
    end
  end

  class InvalidCollectionArgumentError < BaseError
    MESSAGE = "The value of the first argument passed to `with_collection` isn't a valid collection. " \
      "Make sure it responds to `to_ary`."
      .freeze
  end

  class ContentSlotNameError < StandardError
    MESSAGE = "COMPONENT declares a slot named content, which is a reserved word in ViewComponent.\n\n" \
      "Content passed to a ViewComponent as a block is captured and assigned to the `content` accessor without having to create an explicit slot.\n\n" \
      "To fix this issue, either use the `content` accessor directly or choose a different slot name."
      .freeze

    def initialize(klass_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s))
    end
  end

  class InvalidSlotDefinitionError < BaseError
    MESSAGE = "Invalid slot definition. Please pass a class, " \
      "string, or callable (that is proc, lambda, etc)"
      .freeze
  end

  class InvalidSlotNameError < StandardError
  end

  class SlotPredicateNameError < InvalidSlotNameError
    MESSAGE = "COMPONENT declares a slot named SLOT_NAME, which ends with a question mark.\n\n" \
      "This isn't allowed because the ViewComponent framework already provides predicate " \
      "methods ending in `?`.\n\n" \
      "To fix this issue, choose a different name."
      .freeze

    def initialize(klass_name, slot_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("SLOT_NAME", slot_name.to_s))
    end
  end

  class RedefinedSlotError < StandardError
    MESSAGE = "COMPONENT declares the SLOT_NAME slot multiple times.\n\n" \
      "To fix this issue, choose a different slot name."
      .freeze

    def initialize(klass_name, slot_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("SLOT_NAME", slot_name.to_s))
    end
  end

  class ReservedSingularSlotNameError < InvalidSlotNameError
    MESSAGE = "COMPONENT declares a slot named SLOT_NAME, which is a reserved word in the ViewComponent framework.\n\n" \
      "To fix this issue, choose a different name."
      .freeze

    def initialize(klass_name, slot_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("SLOT_NAME", slot_name.to_s))
    end
  end

  class ReservedPluralSlotNameError < InvalidSlotNameError
    MESSAGE = "COMPONENT declares a slot named SLOT_NAME, which is a reserved word in the ViewComponent framework.\n\n" \
      "To fix this issue, choose a different name."
      .freeze

    def initialize(klass_name, slot_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("SLOT_NAME", slot_name.to_s))
    end
  end

  class UncountableSlotNameError < InvalidSlotNameError
    MESSAGE = "COMPONENT declares a slot named SLOT_NAME, which is an uncountable word\n\n" \
      "To fix this issue, choose a different name."
      .freeze

    def initialize(klass_name, slot_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s).gsub("SLOT_NAME", slot_name.to_s))
    end
  end

  class ContentAlreadySetForPolymorphicSlotError < StandardError
    MESSAGE = "Content for slot SLOT_NAME has already been provided.".freeze

    def initialize(slot_name)
      super(MESSAGE.gsub("SLOT_NAME", slot_name.to_s))
    end
  end

  class NilWithContentError < BaseError
    MESSAGE = "No content provided to `#with_content` for #{self}.\n\n" \
      "To fix this issue, pass a value."
      .freeze
  end

  class ReusedInstanceError < StandardError
    MESSAGE = "ViewComponent instances are single-use; a COMPONENT instance was rendered more than once.\n\n" \
      "Reusing a component instance across renders can leak request-scoped state " \
      "(controller, helpers, request, view_flow, slot content, `with_content`) from an earlier render " \
      "into a later one, which has security and correctness implications (GHSA-8qw7-6phv-7q6p).\n\n" \
      "To fix this issue, create a new component instance per render."
      .freeze

    def initialize(klass_name)
      super(MESSAGE.gsub("COMPONENT", klass_name.to_s))
    end
  end

  class TranslateCalledBeforeRenderError < BaseError
    MESSAGE = "`#translate` can't be used before rendering as it depends " \
      "on the view context that only exists once a ViewComponent is passed to " \
      "the Rails render pipeline.\n\n" \
      "It's sometimes possible to fix this issue by moving code dependent on " \
      "`#translate` to a [`#before_render` method](https://viewcomponent.org/api.html#before_render--void)."
      .freeze
  end

  class HelpersCalledBeforeRenderError < BaseError
    MESSAGE = "`#helpers` can't be used before rendering as it depends " \
      "on the view context that only exists once a ViewComponent is passed to " \
      "the Rails render pipeline.\n\n" \
      "It's sometimes possible to fix this issue by moving code dependent on " \
      "`#helpers` to a [`#before_render` method](https://viewcomponent.org/api.html#before_render--void)."
      .freeze
  end

  class ControllerCalledBeforeRenderError < BaseError
    MESSAGE = "`#controller` can't be used before rendering, as it depends " \
      "on the view context that only exists once a ViewComponent is passed to " \
      "the Rails render pipeline.\n\n" \
      "It's sometimes possible to fix this issue by moving code dependent on " \
      "`#controller` to a [`#before_render` method](https://viewcomponent.org/api.html#before_render--void)."
      .freeze
  end

  class SystemTestControllerNefariousPathError < BaseError
    MESSAGE = "ViewComponent SystemTest controller attempted to load a file outside of the expected directory.".freeze
  end

  class AlreadyDefinedPolymorphicSlotSetterError < StandardError
    MESSAGE = "A method called 'SETTER_METHOD_NAME' already exists and would be overwritten by the 'SETTER_NAME' polymorphic " \
      "slot setter.\n\nPlease choose a different setter name."
      .freeze

    def initialize(setter_method_name, setter_name)
      super(MESSAGE.gsub("SETTER_METHOD_NAME", setter_method_name.to_s).gsub("SETTER_NAME", setter_name.to_s))
    end
  end

  class CacheDigestTemplateError < StandardError
    MESSAGE = "The synthetic cache digest template for COMPONENT was rendered.\n\n" \
      "This template exists only so Rails can compute a cache digest for the " \
      "component and is never meant to be rendered. Render the component " \
      "itself instead."
      .freeze

    def initialize(component_name)
      super(MESSAGE.gsub("COMPONENT", component_name.to_s))
    end
  end

  class UndefinedCacheKeyMethodError < StandardError
    MESSAGE = "`cache_on` declared `METHOD` on COMPONENT, but no such method is defined.\n\n" \
      "To fix this issue, define `METHOD` or remove it from `cache_on`."
      .freeze

    def initialize(component_name, method_name)
      super(MESSAGE.gsub("COMPONENT", component_name.to_s).gsub("METHOD", method_name.to_s))
    end
  end

  class ContentPassedToCachedComponentError < StandardError
    MESSAGE = "COMPONENT declares `cache_on`, so it caches its own output, but its caller passed it content.\n\n" \
      "Content and slots set by the caller aren't part of the cache key, so caching them would risk " \
      "serving one caller's content to another.\n\n" \
      "To fix this issue, either remove `cache_on` from COMPONENT, or move the content into the " \
      "component and derive it from the values declared in `cache_on`."
      .freeze

    def initialize(component_name)
      super(MESSAGE.gsub("COMPONENT", component_name.to_s))
    end
  end

  class UnknownConfigOptionError < StandardError
    def initialize(option, renamed_to: nil, removed: false, hint: nil, valid_options: [])
      message = if renamed_to
        "`#{option}` was renamed to `#{renamed_to}` in ViewComponent 4.0."
      elsif removed
        "`#{option}` was removed in ViewComponent 4.0."
      else
        "`#{option}` isn't a ViewComponent configuration option. " \
          "Valid options are: #{valid_options.join(", ")}."
      end

      super([message, hint].compact.join(" "))
    end
  end
end
