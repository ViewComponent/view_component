# frozen_string_literal: true

class ActionMenuPanelWrapperComponent < ViewComponent::Base
  def call
    render("shared/action_menu_panel")
  end
end
