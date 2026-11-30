# frozen_string_literal: true

require "view_component/errors"

# :nodoc:
class ViewComponentsSystemTestController < ActionController::Base
  if Rails.env.test?
    before_action :validate_file_path

    def self.temp_dir
      @_tmpdir ||= FileUtils.mkdir_p("./tmp/view_components/").first
    end

    rescue_from ViewComponent::SystemTestControllerNefariousPathError, with: :render_not_found
    rescue_from Errno::ENOENT, with: :render_not_found

    def system_test_entrypoint
      render(file: @path)
    end

    private

    def render_not_found
      head(:not_found)
    end

    # Ensure that the file path is valid and doesn't target files outside
    # the expected directory (e.g. via a path traversal or symlink attack)
    def validate_file_path
      base_path = ::File.realpath(self.class.temp_dir)
      @path = ::File.realpath(params.permit(:file)[:file], base_path)
      allowed_prefix = "#{base_path}#{::File::SEPARATOR}"
      unless @path == base_path || @path.start_with?(allowed_prefix)
        raise ViewComponent::SystemTestControllerNefariousPathError
      end
    end
  end
end
