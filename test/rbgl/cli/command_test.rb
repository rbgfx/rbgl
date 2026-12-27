# frozen_string_literal: true

require_relative "../../test_helper"
require "open3"
require "rbconfig"

class RBGLCommandTest < Test::Unit::TestCase
  test "prints the help" do
    assert_equal rbgl("--help"), rbgl("help")
  end

  test "prints the version" do
    output, status = rbgl("--version")

    assert_equal "#{RBGL::VERSION}\n", output
    assert_equal 0, status.exitstatus
  end

  test "reports wrong options with the usage" do
    ["--unknown", "--json=1"].each do |option|
      output, status = rbgl("doctor", option)

      assert_match(/#{option}\n+Usage: rbgl/, output)
      assert_equal 1, status.exitstatus
    end
  end

  private

  def rbgl(*arguments)
    Open3.capture2e(RbConfig.ruby, File.expand_path("../../../exe/rbgl", __dir__), *arguments)
  end
end
