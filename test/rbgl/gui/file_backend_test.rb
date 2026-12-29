# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"

class FileBackendTest < Test::Unit::TestCase
  setup do
    @tmpdir = Dir.mktmpdir
    @backend = RBGL::GUI::FileBackend.new(10, 10, "Test", format: :ppm, output_dir: @tmpdir)
    @fb = RBGL::Engine::Framebuffer.new(10, 10)
  end

  teardown do
    FileUtils.rm_rf(@tmpdir)
  end

  test "initializes with default format and output_dir" do
    backend = RBGL::GUI::FileBackend.new(640, 480)
    assert_equal 640, backend.width
    assert_equal 480, backend.height
  end

  test "creates nested output directories" do
    output_dir = File.join(@tmpdir, "nested", "frames")
    backend = RBGL::GUI::FileBackend.new(10, 10, output_dir: output_dir)

    backend.present(@fb)

    assert File.exist?(File.join(output_dir, "frame_00000.ppm"))
  end

  test "defaults to one frame as a file output safety limit" do
    @backend.present(@fb)

    assert_true @backend.should_close?
    assert_equal 1, @backend.max_frames
  end

  test "accepts string format values" do
    backend = RBGL::GUI::FileBackend.new(10, 10, "Test", format: "bmp", output_dir: @tmpdir)

    backend.present(@fb)

    assert File.exist?(File.join(@tmpdir, "frame_00000.bmp"))
  end

  test "accepts string ppm mode values" do
    backend = RBGL::GUI::FileBackend.new(10, 10, "Test", ppm_mode: "binary", output_dir: @tmpdir)

    backend.present(@fb)

    assert File.exist?(File.join(@tmpdir, "frame_00000.ppm"))
  end

  test "writes PNG when tessel is installed" do
    begin
      require "tessel"
    rescue LoadError
      omit("tessel gem is not installed")
    end
    backend = RBGL::GUI::FileBackend.new(10, 10, "Test", format: :png, output_dir: @tmpdir)

    backend.present(@fb)

    assert File.exist?(File.join(@tmpdir, "frame_00000.png"))
  end

  test "rejects unsupported ppm modes" do
    assert_raise(ArgumentError) do
      RBGL::GUI::FileBackend.new(10, 10, "Test", ppm_mode: :raw, output_dir: @tmpdir)
    end
  end

  test "rejects ppm mode for non ppm format" do
    assert_raise(ArgumentError) do
      RBGL::GUI::FileBackend.new(10, 10, "Test", format: :bmp, ppm_mode: :binary, output_dir: @tmpdir)
    end
  end

  test "should_close? returns false initially" do
    assert_false @backend.should_close?
  end

  test "close sets should_close to true" do
    @backend.close
    assert_true @backend.should_close?
  end

  test "poll_events returns an empty array" do
    assert_equal [], @backend.poll_events
  end

  test "present creates PPM file" do
    assert_true @backend.present(@fb)
    assert File.exist?(File.join(@tmpdir, "frame_00000.ppm"))
  end

  test "present increments frame count" do
    @backend.present(@fb)
    @backend.present(@fb)
    assert File.exist?(File.join(@tmpdir, "frame_00000.ppm"))
    assert File.exist?(File.join(@tmpdir, "frame_00001.ppm"))
  end

  test "present with binary PPM mode" do
    backend = RBGL::GUI::FileBackend.new(10, 10, "Test", format: :ppm, ppm_mode: :binary, output_dir: @tmpdir)
    backend.present(@fb)
    assert File.exist?(File.join(@tmpdir, "frame_00000.ppm"))
  end

  test "present with BMP format" do
    backend = RBGL::GUI::FileBackend.new(10, 10, "Test", format: :bmp, output_dir: @tmpdir)
    backend.present(@fb)
    file = File.join(@tmpdir, "frame_00000.bmp")
    assert File.exist?(file)

    # Verify BMP header
    content = File.binread(file)
    assert_equal "BM", content[0, 2]
  end

  test "BMP files hold padded rows from the bottom to the top" do
    framebuffer = RBGL::Engine::Framebuffer.new(3, 2)
    [[0, 0, 1, 0.2, 0.4], [2, 0, 0, 1, 0], [1, 1, 0.6, 0, 1]].each { |x, y, *color| framebuffer.set_pixel(x, y, Larb::Color.new(*color, 1)) }
    RBGL::GUI::FileBackend.new(3, 2, "Test", format: :bmp, output_dir: @tmpdir).present(framebuffer)
    header = ["BM", 78, 0, 54, 40, 3, 2, 1, 24, 0, 24, 2835, 2835, 0, 0].pack("a2V6v2V6")

    assert_equal header.bytes + [0, 0, 0, 255, 0, 153, 0, 0, 0, 0, 0, 0] + [102, 51, 255, 0, 0, 0, 0, 255, 0, 0, 0, 0],
                 File.binread(File.join(@tmpdir, "frame_00000.bmp")).bytes
  end

  test "set_max_frames limits frames" do
    @backend.set_max_frames(2)
    @backend.present(@fb)
    assert_false @backend.should_close?
    @backend.present(@fb)
    assert_true @backend.should_close?
  end

  test "max_frames writer accepts nil for explicit unlimited output" do
    @backend.max_frames = nil

    2.times { @backend.present(@fb) }

    assert_false @backend.should_close?
  end

  test "max_frames writer rejects non-positive limits" do
    assert_raise(ArgumentError) { @backend.max_frames = 0 }
    assert_raise(ArgumentError) { @backend.max_frames = "invalid" }
  end

  test "waiting for events does not delay files" do
    Dir.mktmpdir do |directory|
      window = RBGL::GUI::Window.new(width: 1, height: 1, backend: :file, output_dir: directory, max_frames: 3, target_fps: nil)
      assert_true window.wait_events
      window.run(wait: true)
      assert_equal 3, Dir.children(directory).length
    end
  end
end
