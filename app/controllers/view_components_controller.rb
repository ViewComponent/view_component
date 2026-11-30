# frozen_string_literal: true

require "rails/application_controller"

# :nodoc:
class ViewComponentsController < Rails::ApplicationController
  include ViewComponent::PreviewActions
end
