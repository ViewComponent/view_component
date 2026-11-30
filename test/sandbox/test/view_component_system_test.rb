# frozen_string_literal: true

require "test_helper"

class ViewComponentSystemTest < ViewComponent::SystemTestCase
  driven_by :system_test_driver

  # Ruby head ships a net-protocol whose Net::BufferedIO#readuntil signature
  # doesn't match Ruby head's IO, which prevents Capybara from booting its
  # server. Skip these system tests on Ruby head until upstream catches up.
  if RUBY_VERSION.start_with?("4.1.")
    setup { skip "Skipping system tests on Ruby head (net-protocol/Capybara incompatible)" }
  end

  def test_simple_js_interaction_in_browser_without_layout
    with_rendered_component_path(render_inline(SimpleJavascriptInteractionWithJsIncludedComponent.new)) do |path|
      visit(path)

      assert(find("[data-hidden-field]", visible: false))
      find("[data-button]", text: "Click Me To Reveal Something Cool").click
      assert(find("[data-hidden-field]", visible: true))
    end
  end

  def test_simple_js_interaction_in_browser_with_layout
    with_rendered_component_path(
      render_inline(SimpleJavascriptInteractionWithoutJsIncludedComponent.new),
      layout: "application"
    ) do |path|
      visit(path)

      assert(find("[data-hidden-field]", visible: false))
      find("[data-button]", text: "Click Me To Reveal Something Cool").click
      assert(find("[data-hidden-field]", visible: true))
    end
  end

  def test_component_with_params
    with_rendered_component_path(render_inline(TitleWrapperComponent.new(title: "awesome-title"))) do |path|
      visit(path)

      assert(find("div", text: "awesome-title"))
    end
  end

  def test_components_with_slots
    assert_nothing_raised do
      with_rendered_component_path(
        render_inline(SlotsComponent.new) do |component|
          component.with_title do
            "This is my title!"
          end
        end
      ) do |path|
        visit(path)

        find(".title", text: "This is my title!")
      end
    end
  end

  def test_layout_is_not_nested
    with_rendered_component_path(render_inline(MyComponent.new), layout: "application") do |path|
      visit(path)

      assert(find("div", text: "hello,world!"))
      assert_no_selector("body > title", visible: false)
    end
  end
end
