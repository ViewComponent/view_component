# frozen_string_literal: true

require "test_helper"

class SlotableTest < ViewComponent::TestCase
  def test_renders_slots
    render_inline(SlotsComponent.new(classes: "mt-4")) do |component|
      component.with_title do
        "This is my title!"
      end

      component.with_subtitle do
        "This is my subtitle!"
      end

      component.with_tab do
        "Tab A"
      end

      component.with_tab do
        "Tab B"
      end

      component.with_item do
        "Item A"
      end

      component.with_item(highlighted: true) do
        "Item B"
      end

      component.with_item do
        "Item C"
      end

      component.with_footer(classes: "text-blue") do
        "This is the footer"
      end
    end

    assert_selector(".card.mt-4")

    assert_selector(".title", text: "This is my title!")

    assert_selector(".subtitle", text: "This is my subtitle!")

    assert_selector(".tab", text: "Tab A")
    assert_selector(".tab", text: "Tab B")

    assert_selector(".item", count: 3)
    assert_selector(".item.highlighted", count: 1)
    assert_selector(".item.normal", count: 2)

    assert_selector(".footer.text-blue")
  end

  def test_renders_slots_in_inherited_components
    render_inline(InheritedSlotsComponent.new(classes: "mt-4")) do |component|
      component.with_title do
        "This is my title!"
      end

      component.with_subtitle do
        "This is my subtitle!"
      end

      component.with_tab do
        "Tab A"
      end

      component.with_tab do
        "Tab B"
      end

      component.with_item do
        "Item A"
      end

      component.with_item(highlighted: true) do
        "Item B"
      end

      component.with_item do
        "Item C"
      end

      component.with_footer(classes: "text-blue") do
        "This is the footer"
      end
    end

    assert_selector(".card.mt-4")

    assert_selector(".title", text: "This is my title!")

    assert_selector(".subtitle", text: "This is my subtitle!")

    assert_selector(".tab", text: "Tab A")
    assert_selector(".tab", text: "Tab B")

    assert_selector(".item", count: 3)
    assert_selector(".item.highlighted", count: 1)
    assert_selector(".item.normal", count: 2)

    assert_selector(".footer.text-blue", text: "This is the footer")
  end

  def test_renders_slots_with_empty_collections
    render_inline(SlotsComponent.new) do |component|
      component.with_title do
        "This is my title!"
      end

      component.with_subtitle do
        "This is my subtitle!"
      end

      component.with_footer do
        "This is the footer"
      end
    end

    assert_text("No tabs provided")
    assert_text("No items provided")
  end

  def test_renders_slots_via_with_slot_content_helper
    render_inline(
      SlotsComponent
        .new
        .with_title_content("This is my title!")
        .with_subtitle_content("This is my subtitle!")
        .with_tab_content("Tab A")
    )

    assert_selector(".title", text: "This is my title!")
    assert_selector(".subtitle", text: "This is my subtitle!")
    assert_selector(".tab", text: "Tab A")
  end

  def test_renders_slots_template_raise_with_unknown_slot
    assert_raises(NoMethodError) do
      render_inline(SlotsComponent.new) do |component|
        component.with_foo { "Hello!" }
      end
    end
  end

  def test_sub_component_raise_with_duplicate_slot_name
    exception = assert_raises(ViewComponent::RedefinedSlotError) do
      SlotsComponent.renders_one(:title)
    end

    assert_includes(exception.message, "declares the title slot multiple times")
  end

  def test_sub_component_with_positional_args
    render_inline(SlotsWithPosArgComponent.new) do |component|
      component.with_item("my item", classes: "hello") { "My rad item" }
    end

    assert_selector(".item", text: "my item")
    assert_selector(".item-content", text: "My rad item")
  end

  def test_sub_component_template_rendering
    render_inline(Nested::SlotsComponent.new) do |component|
      component.with_item do |sub_component|
        sub_component.with_thing do
          "My rad thing"
        end
      end
    end

    assert_selector(".thing", text: "My rad thing")
  end

  def test_slot_with_component_delegate
    render_inline(SlotsDelegateComponent.new) do |component|
      component.with_item do
        "Item A"
      end

      component.with_item(highlighted: true) do
        "Item B"
      end

      component.with_item do
        "Item C"
      end
    end

    assert_selector(".item", count: 3)
    assert_selector(".item.highlighted", count: 1)
    assert_selector(".item.normal", count: 2)
  end

  def test_slot_with_respond_to
    component = SlotsDelegateComponent.new

    render_inline(component) do |c|
      c.with_item do
        "Item A"
      end
    end

    assert(component.items.first.respond_to?(:classes))
  end

  def test_slot_without_component_raises_no_method_error
    component = SlotsComponent.new

    render_inline(component) do |c|
      c.with_title { "Title" }
      c.with_subtitle.with_content("Subtitle")
      c.with_footer { "Footer" }
    end

    default_component = SlotableDefaultComponent.new
    render_inline(default_component)

    {
      block: component.title,
      with_content: component.subtitle,
      lambda: component.footer,
      default: default_component.header
    }.each do |kind, slot|
      error = assert_raises(NoMethodError) { slot.unknown_method }
      assert_equal(:unknown_method, error.name)
      assert(slot.equal?(error.receiver), "#{kind} slot: raised on #{error.receiver.class}")

      error = assert_raises(NoMethodError) { slot.to_a }
      assert(slot.equal?(error.receiver), "#{kind} slot: to_a raised on #{error.receiver.class}")
    end
  end

  def test_slot_forwards_kwargs_to_component
    component = SlotsComponent.new

    render_inline(component) do |c|
      c.with_item do
        "Item A"
      end
    end

    assert_equal(component.items.first.method_with_kwargs(foo: :bar), {foo: :bar})
  end

  def test_slot_with_collection
    render_inline(SlotsDelegateComponent.new) do |component|
      component.with_items([{highlighted: false}, {highlighted: true}, {highlighted: false}]) do
        "My Item"
      end
    end

    assert_selector(".item", count: 3, text: "My Item")
    assert_selector(".item.highlighted", count: 1)
    assert_selector(".item.normal", count: 2)
  end

  def test_slot_with_collection_passes_items_that_respond_to_to_a_as_one_argument
    link_class = Struct.new(:name, :href)
    component_class = Class.new(ViewComponent::Base) do
      def self.name = "TemporaryComponent"

      renders_many(:links, -> (link) { link_to(link.name, link.href) })
      renders_many(:dates, -> (time) { content_tag(:time, time.year) })

      def call
        safe_join(links + dates)
      end
    end

    render_inline(component_class.new) do |component|
      component.with_links([link_class.new("Home", "/"), link_class.new("About", "/about")])
      component.with_dates([Time.utc(2026, 1, 2)])
    end

    assert_selector("a[href='/']", text: "Home")
    assert_selector("a[href='/about']", text: "About")
    assert_selector("time", text: "2026")
  end

  def test_slot_with_collection_passes_array_and_nil_items_as_argument_lists
    component_class = Class.new(ViewComponent::Base) do
      def self.name = "TemporaryComponent"

      renders_many(:links, -> (name = "Home", href = "/") { link_to(name, href) })

      def call
        safe_join(links)
      end
    end

    render_inline(component_class.new) do |component|
      component.with_links([["About", "/about"], nil])
    end

    assert_selector("a[href='/about']", text: "About")
    assert_selector("a[href='/']", text: "Home")
  end

  def test_slot_with_collection_returns_slots
    render_inline(SlotsDelegateComponent.new) do |component|
      component
        .with_items([{highlighted: false}, {highlighted: true}, {highlighted: false}])
        .each_with_index do |slot, index|
          slot.with_content("My Item #{index + 1}")
        end
    end

    assert_selector(".item", count: 1, text: "My Item 1")
    assert_selector(".item", count: 1, text: "My Item 2")
    assert_selector(".item", count: 1, text: "My Item 3")
    assert_selector(".item.highlighted", count: 1)
    assert_selector(".item.normal", count: 2)
  end

  def test_renders_nested_content_in_order
    render_inline(TitleWrapperComponent.new(title: "Hello world!"))

    assert_selector("h1", text: /Hello world/)
    assert_text(/Hello world/, count: 1)
  end

  # In a previous implementation of slots,
  # the list of slots registered to a component
  # was accidentally assigned to all components!
  def test_sub_components_pollution
    new_component_class = Class.new(ViewComponent::Base)
    # this returned:
    # [SlotsComponent::Subtitle, SlotsComponent::Tab...]
    assert_empty(new_component_class.registered_slots)
  end

  def test_renders_slots_with_before_render_hook
    render_inline(SlotsBeforeRenderComponent.new) do |component|
      component.with_title do
        "This is my title!"
      end

      component.with_greeting do
        "John Doe"
      end

      component.with_greeting do
        "Jane Doe"
      end
    end

    assert_selector("h1", text: "Testing - This is my title!")
    assert_selector(".greeting", text: "Hello, John Doe")
    assert_selector(".greeting", text: "Hello, Jane Doe")
  end

  def test_slots_accessible_in_render_predicate
    render_inline(SlotsRenderPredicateComponent.new) do |component|
      component.with_title do
        "This is my title!"
      end
    end

    assert_selector("h1", text: "This is my title!")
  end

  def test_slots_without_render_block
    render_inline(SlotsWithoutContentBlockComponent.new) do |component|
      component.with_title(title: "This is my title!")
    end

    assert_selector("h1", text: "This is my title!")
  end

  def test_slot_with_block_content
    render_inline(SlotsBlockComponent.new)

    assert_selector("p", text: "Footer part 1")
    assert_selector("p", text: "Footer part 2")
  end

  def test_lambda_slot_with_missing_block
    assert_nothing_raised do
      render_inline(SlotsComponent.new(classes: "mt-4")) do |component|
        component.with_footer(classes: "text-blue")
      end
    end
  end

  def test_slot_with_nested_blocks_content_selectable_true
    render_inline(NestedSharedState::TableComponent.new(selectable: true)) do |table_card|
      table_card
        .with_header(
          "regular_argument",
          class_names: "table__header extracted_kwarg",
          data: {splatted_kwarg: "splatted_keyword_argument"}
        ) do |header|
          header.with_cell { "Cell1" }
          header.with_cell(class_names: "-has-sort") { "Cell2" }
        end
    end

    assert_selector("div.table div.table__header div.table__cell", text: "Cell1")
    assert_selector("div.table div.table__header div.table__cell.-has-sort", text: "Cell2")

    # Check shared data through Proc
    assert_selector("div.table div.table__header span", text: "Selectable")

    # Check regular arguments
    assert_selector("div.table div.table__header[data-argument=\"regular_argument\"]")

    # Check extracted keyword argument
    assert_selector("div.table div.table__header.extracted_kwarg")

    # Check splatted keyword arguments
    assert_selector("div.table div.table__header[data-splatted-kwarg=\"splatted_keyword_argument\"]")
  end

  def test_slot_with_nested_blocks_content_selectable_false
    render_inline(NestedSharedState::TableComponent.new(selectable: false)) do |table_card|
      table_card.with_header do |header|
        header.with_cell { "Cell1" }
        header.with_cell(class_names: "-has-sort") { "Cell2" }
      end
    end

    assert_selector("div.table div.table__header div.table__cell", text: "Cell1")
    assert_selector("div.table div.table__header div.table__cell.-has-sort", text: "Cell2")

    # Check shared data through Proc
    refute_selector("div.table div.table__header span", text: "Selectable")
  end

  def test_component_raises_when_given_content_slot_name
    exception = assert_raises(ViewComponent::ContentSlotNameError) do
      Class.new(ViewComponent::Base) do
        renders_one(:content)
      end
    end

    assert_includes(exception.message, "declares a slot named content")
    assert_includes(exception.message, "without having to create")
  end

  def test_component_raises_when_given_invalid_slot_name
    exception = assert_raises(ViewComponent::ReservedSingularSlotNameError) do
      Class.new(ViewComponent::Base) do
        renders_one(:render)
      end
    end

    assert_includes(exception.message, "declares a slot named render")
  end

  def test_component_raises_when_given_one_slot_name_ending_with_question_mark
    exception = assert_raises(ViewComponent::SlotPredicateNameError) do
      Class.new(ViewComponent::Base) do
        renders_one(:item?)
      end
    end

    assert_includes(exception.message, "declares a slot named item?, which ends with a question mark")
  end

  def test_component_raises_when_given_invalid_slot_name_for_has_many
    exception = assert_raises(ViewComponent::ReservedPluralSlotNameError) do
      Class.new(ViewComponent::Base) do
        renders_many(:contents)
      end
    end

    assert_includes(exception.message, "declares a slot named contents")
  end

  def test_component_raises_when_given_many_slot_name_ending_with_question_mark
    exception = assert_raises(ViewComponent::SlotPredicateNameError) do
      Class.new(ViewComponent::Base) do
        renders_many(:items?)
      end
    end

    assert_includes(exception.message, "declares a slot named items?, which ends with a question mark")
  end

  def test_renders_pass_through_slot_using_with_content
    component = SlotsComponent.new
    component.with_title("some_argument").with_content("This is my title!")

    render_inline(component)
    assert_selector(".title", text: "This is my title!")
  end

  def test_renders_lambda_slot_using_with_content
    component = SlotsComponent.new
    component.with_item(highlighted: false).with_content("This is my item!")

    render_inline(component)
    assert_selector(".item.normal", text: "This is my item!")
  end

  def test_renders_component_slot_using_with_content
    component = SlotsComponent.new
    component.with_extra(message: "My message").with_content("This is my content!")

    render_inline(component)
    assert_selector(".extra") do
      assert_text("This is my content!")
      assert_text("My message")
    end
  end

  def test_raises_if_using_both_block_content_and_with_content
    error = assert_raises(ViewComponent::DuplicateSlotContentError) do
      component = SlotsComponent.new
      slot = component.with_title("some_argument")
      slot.with_content("This is my title!")
      slot.__vc_content_block = "some block"

      render_inline(component)
    end

    assert_includes(error.message, "It looks like a block was provided after calling")
  end

  def test_renders_lambda_slot_with_no_args
    render_inline(SlotsWithEmptyLambdaComponent.new) do |component|
      component.with_item { "Item 1" }
      component.with_item { "Item 2" }
      component.with_item { "Item 3" }
    end

    assert_selector(".item") do
      assert_selector("h1", text: "Title 1")
      assert_selector(".item-content", text: "Item 1")
    end

    assert_selector(".item") do
      assert_selector("h1", text: "Title 2")
      assert_selector(".item-content", text: "Item 2")
    end

    assert_selector(".item") do
      assert_selector("h1", text: "Title 3")
      assert_selector(".item-content", text: "Item 3")
    end
  end

  def test_supports_with_setters
    render_inline(SlotsComponent.new(classes: "mt-4")) do |component|
      component.with_title.with_content("This is my title!")
      component.with_subtitle.with_content("This is my subtitle!")
      component.with_tab.with_content("Tab A")
      component.with_tab.with_content("Tab B")
      component.with_item.with_content("Item A")
      component.with_item(highlighted: true).with_content("Item B")
      component.with_item.with_content("Item C")

      component.with_footer(classes: "text-blue") do
        "This is the footer"
      end
    end

    assert_selector(".card.mt-4")

    assert_selector(".title", text: "This is my title!")

    assert_selector(".subtitle", text: "This is my subtitle!")

    assert_selector(".tab", text: "Tab A")
    assert_selector(".tab", text: "Tab B")

    assert_selector(".item", count: 3)
    assert_selector(".item.highlighted", count: 1)
    assert_selector(".item.normal", count: 2)

    assert_selector(".footer.text-blue")
  end

  def test_supports_with_setters_plural
    render_inline(SlotsComponent.new(classes: "mt-4")) do |component|
      component.with_items([{highlighted: true}, {highlighted: false}])
    end

    assert_selector(".item", count: 2)
    assert_selector(".item.highlighted", count: 1)
  end

  def test_supports_with_setters_plural_non_hash
    render_inline(SlotsComponent.new(classes: "mt-4")) do |component|
      component.with_posts([Post.new(title: "Title A"), Post.new(title: "Title B")])
      component.with_post(Post.new(title: "Title C"))
    end

    assert_selector(".post-title", count: 3)
    assert_selector(".post-title", text: "Title A")
    assert_selector(".post-title", text: "Title B")
    assert_selector(".post-title", text: "Title C")
  end

  def test_polymorphic_slot_with_setters
    render_inline(PolymorphicSlotComponent.new) do |component|
      component.with_header_standard { "standard" }
      component.with_foo_field(class_names: "custom-foo1")
      component.with_bar_field(class_names: "custom-bar1")
      component.with_item_foo(class_names: "custom-foo2")
      component.with_item_bar(class_names: "custom-bar2")
    end

    assert_selector("div .standard", text: "standard")
    assert_selector("div .foo.custom-foo1")
    assert_selector("div .bar.custom-bar1")
    assert_selector("div .foo.custom-foo2")
    assert_selector("div .bar.custom-bar2")
  end

  def test_slot_setters_do_not_allocate_a_hash_to_forward_arguments
    skip("Argument forwarding allocates before Ruby 3.4") if RUBY_VERSION < "3.4"

    component = ActionListComponent.new
    # Ensure any one-time allocations are done.
    component.with_item

    refute_allocations(Hash) { component.with_item }
  end

  def test_slot_setters_forward_positional_keyword_and_block_arguments
    component_class = Class.new(ViewComponent::Base) do
      def self.name
        "ForwardingSlotsComponent"
      end

      renders_one(
        :title,
        -> (tag = :h1, options = nil, **attributes, &block) do
          content_tag(tag, safe_join([options.inspect, capture(&block)]), **attributes)
        end
      )
      renders_many(:items, -> (*names, separator: ", ") { content_tag(:li, names.join(separator)) })

      def call
        safe_join([title, *items])
      end
    end

    render_inline(component_class.new) do |component|
      component.with_title(:h2, {id: "positional"}, class: "keyword") { "block" }
      component.with_item
      component.with_item("a", "b", separator: "+")
    end

    assert_selector("h2.keyword", text: "#{{id: "positional"}.inspect}block")
    assert_no_selector("h2#positional")
    assert_selector("li", count: 2)
    assert_selector("li", text: "a+b")
  end

  def test_slot_setters_with_names_that_cannot_be_written_as_a_method_definition
    component_class = Class.new(ViewComponent::Base) do
      def self.name
        "UnusualSlotNamesComponent"
      end

      renders_one(:"sub-title", -> (text:, &block) { content_tag(:h2, text + capture(&block)) })
      renders_one(:"side-note", types: {plain: -> (text:) { content_tag(:small, text) }})

      def call
        safe_join([public_send(:"sub-title"), public_send(:"side-note")])
      end
    end

    render_inline(component_class.new) do |component|
      component.public_send(:"with_sub-title", text: "sub") { "title" }
      component.public_send(:"with_side-note_plain", text: "note")
    end

    assert_selector("h2", text: "subtitle")
    assert_selector("small", text: "note")
  end

  def test_polymorphic_slot_setter_collision
    error = assert_raises(ViewComponent::AlreadyDefinedPolymorphicSlotSetterError) do
      Class.new(ViewComponent::Base) do
        renders_one(:foo)

        renders_one(
          :field,
          types: {
            text: nil,
            select: {as: :foo}
          }
        )
      end
    end

    assert_equal(
      "A method called 'with_foo' already exists and would be overwritten by the 'foo' polymorphic " \
        "slot setter.\n\nPlease choose a different setter name.",
      error.message
    )
  end

  def test_polymorphic_slot_with_shorthand
    render_inline(PolymorphicSlotComponent.new.with_item_passthrough_content("standard"))

    assert_text("standard")
  end

  def test_polymorphic_slot_predicate
    render_inline(PolymorphicSlotComponent.new) do |component|
      component.with_item_foo(class_names: "custom-foo")
      component.with_item_bar(class_names: "custom-bar")
    end

    assert_no_selector("div#header")
  end

  def test_supports_with_collection_setter
    render_inline(SlotsComponent.new(classes: "mt-4")) do |component|
      component.with_items([{}, {highlighted: true}, {}])
    end

    assert_selector(".item", count: 3)
    assert_selector(".item.highlighted", count: 1)
  end

  def test_slot_type_single
    assert_equal(:single, SlotsComponent.slot_type(:title))
  end

  def test_slot_type_collection
    assert_equal(:collection, SlotsComponent.slot_type(:tabs))
  end

  def test_slot_type_collection_item?
    assert_equal(:collection_item, SlotsComponent.slot_type(:tab))
  end

  def test_slot_type_nil?
    assert_nil(SlotsComponent.slot_type(:junk))
  end

  def test_polymorphic_slot
    render_inline(PolymorphicSlotComponent.new) do |component|
      component.with_header_standard { "standard" }
      component.with_item_foo(class_names: "custom-foo")
      component.with_item_bar(class_names: "custom-bar")
    end

    assert_selector("div .standard", text: "standard")
    assert_selector("div .foo.custom-foo:nth-child(2)")
    assert_selector("div .bar.custom-bar:last")
  end

  def test_polymorphic_slot_non_member
    assert_raises(NoMethodError) do
      render_inline(PolymorphicSlotComponent.new) do |component|
        component.with_item_non_existent
      end
    end
  end

  def test_singular_polymorphic_slot_raises_on_redefinition
    error = assert_raises(ViewComponent::ContentAlreadySetForPolymorphicSlotError) do
      render_inline(PolymorphicSlotComponent.new) do |component|
        component.with_header_standard { "standard" }
        component.with_header_special { "special" }
      end
    end

    assert_includes(error.message, "has already been provided")
  end

  def test_invalid_slot_definition_raises_error
    error = assert_raises(ViewComponent::InvalidSlotDefinitionError) do
      Class.new(ViewComponent::Base) do
        renders_many(:items, :foo)
      end
    end

    assert_includes(error.message, "Invalid slot definition")
  end

  def test_component_delegation_slots_work_with_helpers
    PartialHelper::State.reset

    assert_nothing_raised do
      render_inline(WrapperComponent.new) do |wrapper|
        wrapper.render(PartialSlotHelperComponent.new) do |component|
          component.with_header { }
        end
      end
    end

    assert_equal(1, PartialHelper::State.calls)
  end

  def test_lambda_slot_content_can_be_provided_via_a_block
    render_inline(LambdaSlotComponent.new) do |component|
      component.with_header(classes: "some-class") do
        "This is a header!"
      end
    end

    assert_selector("h1.some-class", text: "This is a header!")
  end

  def test_raises_error_on_conflicting_slot_names
    error = assert_raises(ViewComponent::RedefinedSlotError) do
      Class.new(ViewComponent::Base) do
        renders_one(:conflicting_item)
        renders_many(:conflicting_items)
      end
    end

    assert_includes(error.message, "conflicting_item slot multiple times")
  end

  def test_raises_error_on_conflicting_slot_names_in_reverse_order
    error = assert_raises(ViewComponent::RedefinedSlotError) do
      Class.new(ViewComponent::Base) do
        renders_many(:conflicting_items)
        renders_one(:conflicting_item)
      end
    end

    assert_includes(error.message, "conflicting_items slot multiple times")
  end

  def test_slots_dont_interfere_with_content
    render_inline(PolymorphicWrapperComponent.new) do |c|
      c.section
    end

    assert_selector(".label", text: "the truth is out there")
  end

  def test_content_inside_slotted_component
    component = SlottedContentParentComponent.new
    component.with_child.with_content("Content")

    assert(component.children.first.content?)
  end

  def test_block_content_inside_slotted_component
    component = SlottedContentParentComponent.new
    component.with_child { "Content" }

    assert(component.children.first.content?)
  end

  def test_lambda_slot_content
    component = LambdaSlotComponent.new
    component.with_header(classes: "some-class")

    assert(component.header.content?)
  end

  def test_pass_through_slot_content
    component = SlotsComponent.new
    component.with_title("some_argument").with_content("This is my title!")

    assert(component.title.content?)
  end

  def test_slot_with_content_shorthand
    component = SlotsComponent.new
    component.with_title_content("This is my title!")

    assert(component.title.content?)
  end

  def test_slot_with_unplurialized_name
    exception = assert_raises(ViewComponent::UncountableSlotNameError) do
      Class.new(ViewComponent::Base) do
        renders_many(:series)
      end
    end

    assert_includes(exception.message, "")
  end

  def test_slot_names_cannot_start_with_call_
    assert_raises(ViewComponent::InvalidSlotNameError) do
      Class.new(ViewComponent::Base) do
        renders_one(:call_out_title)
      end
    end

    assert_raises(ViewComponent::InvalidSlotNameError) do
      Class.new(ViewComponent::Base) do
        renders_many(:call_out_titles)
      end
    end
  end

  def test_slot_names_can_start_with_call
    assert_nothing_raised do
      Class.new(ViewComponent::Base) do
        renders_one(:callhome_et)
      end
    end
  end

  def test_inline_html_escape_with_integer
    assert_nothing_raised do
      render_inline(InlineIntegerComponent.new)
    end
  end

  def test_forwarded_slot_renders_correctly
    render_inline(ForwardingSlotWrapperComponent.new)

    assert_text("Target content", count: 1)
  end

  def test_slotable_default
    render_inline(SlotableDefaultComponent.new)

    assert_text("hello,world!", count: 1)
  end

  def test_slotable_default_override
    component = SlotableDefaultComponent.new
    component.with_header_content("foo")

    render_inline(component)

    assert_text("foo", count: 1)
  end

  def test_slotable_default_instance
    render_inline(SlotableDefaultInstanceComponent.new)

    assert_text("hello,world!", count: 1)
  end

  class DefaultHeaderBodyComponent < ViewComponent::Base
    erb_template "<%= content %>"
  end

  class DefaultHeaderComponent < ViewComponent::Base
    renders_one :header
    erb_template "<%= header %><%= header %>"

    def default_header
      @header ||= DefaultHeaderBodyComponent.new.with_content("default header")
    end
  end

  class ConfiguredDefaultHeaderComponent < DefaultHeaderComponent
    def before_render
      header.with_content("configured header")
    end
  end

  def test_default_slot_preserves_configuration_between_accesses
    render_inline(ConfiguredDefaultHeaderComponent.new)

    assert_text("configured header", count: 2)
  end

  def test_default_slot_memoizes_rendered_content
    render_inline(DefaultHeaderComponent.new)

    assert_text("default header", count: 2)
  end

  def test_default_slot_can_be_overridden_after_it_is_read
    DefaultHeaderComponent.__vc_compile(raise_errors: true)
    component = DefaultHeaderComponent.new
    assert_same(component.header, component.header)
    component.with_header_content("override")

    render_inline(component)

    assert_text("override", count: 2)
    refute_text("default header")
  end

  def test_default_slot_method_visibility
    %i[public protected private].each do |visibility|
      component = Class.new(ViewComponent::Base) do
        renders_one(:header)
        define_method(:default_header) { "default" }
        send(visibility, :default_header)
      end

      component.__vc_register_default_slots

      if visibility == :private
        assert_nil(component.registered_slots[:header][:default_method])
      else
        assert_equal(:default_header, component.registered_slots[:header][:default_method])
      end
    end
  end

  def test_inherited_default_slot_methods_are_updated_when_removed
    parent = Class.new(ViewComponent::Base) do
      renders_one(:header)
      define_method(:default_header) { "default" }
    end

    parent.__vc_register_default_slots
    component = Class.new(parent)
    component.__vc_register_default_slots
    assert_equal(:default_header, component.registered_slots[:header][:default_method])

    component.undef_method(:default_header)
    component.__vc_register_default_slots
    assert_nil(component.registered_slots[:header][:default_method])
    assert_equal(:default_header, parent.registered_slots[:header][:default_method])
    assert_equal("default", parent.new.header.to_s)
  end

  def test_subclass_default_slots_do_not_change_parent_or_sibling_slots
    parent = Class.new(ViewComponent::Base) { renders_one(:header) }
    parent.__vc_register_default_slots
    sibling = Class.new(parent)
    child = Class.new(parent) do
      define_method(:default_header) { "child default" }
    end

    child.__vc_register_default_slots

    assert_nil(parent.registered_slots[:header][:default_method])
    assert_nil(sibling.registered_slots[:header][:default_method])
    assert_nil(parent.new.header)
    assert_nil(sibling.new.header)
    assert_equal("child default", child.new.header.to_s)

    parent.__vc_register_default_slots
    sibling.__vc_register_default_slots

    assert_equal("child default", child.new.header.to_s)
  end

  def test_slot_name_can_be_overriden
    # Uses overridden `title` slot method
    render_inline(SlotNameOverrideComponent.new(title: "Simple Title"))

    assert_selector(".title", text: "Simple Title")
  end

  def test_slot_name_override_can_use_super
    # Uses standard `title` slot method via `super`
    render_inline(SlotNameOverrideComponent.new) do |component|
      component.with_title do
        "Block Title with More Complexity"
      end
    end

    assert_selector(".title", text: "Block Title with More Complexity")
  end

  def overriden_slot_name_predicate_returns_false_when_not_set
    render_inline(SlotNameOverrideComponent.new)

    refute_selector(".title")
  end

  def test_overridden_slot_name_can_be_inherited
    render_inline(SlotNameOverrideComponent::SubComponent.new(title: "lowercase"))

    assert_selector(".title", text: "LOWERCASE")
  end

  def test_slot_name_methods_are_not_shared_accross_components
    assert_not_equal(
      SlotsComponent.instance_method(:title).owner,
      SlotNameOverrideComponent::OtherComponent.instance_method(:title).owner
    )
  end

  def test_slot_predicate_before_render_does_not_poison_content_cache
    component = SlotWithContentBlockComponent.new
    component.with_header { "My Header" }

    # Accessing a slot predicate before render_in triggers content evaluation
    # via __vc_get_slot. Without the fix, this caches a nil @__vc_content that
    # persists through render_in, causing the content block to be silently ignored.
    assert(component.header?)

    render_inline(component) do
      "Body content from block"
    end

    assert_selector(".header", text: "My Header")
    assert_selector(".body", text: "Body content from block")
  end

  def test_allows_marking_slot_as_last
    render_inline(LastItemComponent.new) do |component|
      component.with_item("animal")
      component.with_item("feline")
      component.with_item("cat")
    end

    assert_selector(".breadcrumb.active")
  end
end
