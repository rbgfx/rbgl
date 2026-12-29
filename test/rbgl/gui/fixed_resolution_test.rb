# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"
require "rbgl/gui/wayland/backend"
require "rbgl/gui/x11/backend"

class FixedResolutionTest < Test::Unit::TestCase
  class FakeBackend < RBGL::GUI::Backend
    attr_accessor :events
    attr_reader :pictures

    def initialize(...)
      super
      @events = []
      @pictures = []
    end

    def present(framebuffer)
      @pictures << [framebuffer.width, framebuffer.height, framebuffer.to_rgba_bytes.unpack("N*"),
                    framebuffer.to_bgra_bytes.unpack("V*")]
      true
    end

    def poll_events
      @events.tap { @events = [] }
    end

    def should_close?
      false
    end

    def close
    end
  end

  Event = RBGL::GUI::Event
  BLACK = 0x000000FF
  RED = 0xFF0000FF
  BLUE = 0x0000FFFF

  test "a window that grows shows the same picture with bars" do
    backend = FakeBackend.new(2, 1)
    window = RBGL::GUI::Window.new(width: 2, height: 1, resolution: [2, 1], backend: backend)
    resized = false
    window.on(:resize) { resized = true }
    draw = lambda do |context, _delta_time|
      context.framebuffer.set_pixel(0, 0, Larb::Color.red)
      context.framebuffer.set_pixel(1, 0, Larb::Color.blue)
    end

    window.step(&draw)
    [[4, 4], [6, 2], [2, 1]].each do |width, height|
      backend.events = [Event.new(:resize, width: width, height: height)]
      window.step(&draw)
      assert_equal [[width, height], [2, 1], [2, 1], 2.0],
                   [[backend.width, backend.height], [window.width, window.height],
                    [window.context.width, window.context.height], window.context.aspect_ratio]
    end

    assert_false resized
    assert_equal [
      [2, 1, [RED, BLUE]],
      [4, 4, [*[BLACK] * 4, *[RED, RED, BLUE, BLUE] * 2, *[BLACK] * 4]],
      [6, 2, [BLACK, RED, RED, BLUE, BLUE, BLACK] * 2],
      [2, 1, [RED, BLUE]]
    ], backend.pictures.map { |picture| picture.first(3) }
    assert_equal [0xFF000000, 0xFFFF0000, 0xFFFF0000, 0xFF0000FF, 0xFF0000FF, 0xFF000000] * 2, backend.pictures[2][3]
  end

  test "the resolution can differ from the first size of the window" do
    backend = FakeBackend.new(4, 2)
    window = RBGL::GUI::Window.new(width: 4, height: 2, resolution: [2, 1], backend: backend)

    window.set_pixels([RED, BLUE].pack("N*"))
    window.set_pixels([0xFF0000FF, 0xFFFF0000].pack("V*"), format: :bgra)
    window.present_framebuffer

    assert_equal [[RED, RED, BLUE, BLUE] * 2, [BLUE, BLUE, RED, RED] * 2, [BLACK] * 8], backend.pictures.map { |picture| picture[2] }
    assert_raise(ArgumentError) { window.set_pixels("\0" * 32) }
    assert_raise(ArgumentError) { RBGL::GUI::Window.new(width: 4, height: 2, resolution: 2, backend: backend) }
  end

  test "mouse events use the pixels of the picture" do
    backend = FakeBackend.new(100, 100)
    window = RBGL::GUI::Window.new(width: 100, height: 100, resolution: [100, 100], backend: backend)
    positions = []
    window.on(:mouse_move) { |event| positions << [event.x, event.y, event.modifiers] }
    move = ->(x, y, **data) { Event.new(:mouse_move, x: x, y: y, modifiers: [:shift], **data) }

    backend.events = [move.call(10, 20), Event.new(:resize, width: 400, height: 200), move.call(100, 0), move.call(299, 199)]
    window.step
    backend.events = [move.call(90, 20, dx: 4.0, dy: -8.0), Event.new(:scroll, dx: 0, dy: 10)]
    assert_equal [{ type: :mouse_move, x: -5.0, y: 10.0, modifiers: [:shift], dx: 2.0, dy: -4.0 }, { type: :scroll, dx: 0, dy: 10 }],
                 window.poll_events_raw

    assert_equal [[10, 20], [0.0, 0.0], [99.5, 99.5]], positions.map { |position| position.first(2) }
    assert_equal [[-5.0, 10.0], [2.0, -4.0]], [window.mouse_position, window.mouse_delta]
  end

  test "mouse events leave out the bars above and below a wide picture" do
    backend = FakeBackend.new(100, 100)
    window = RBGL::GUI::Window.new(width: 100, height: 100, resolution: [40, 10], backend: backend)
    corners = [[0, 37], [100, 62], [50, 0]].map { |x, y| Event.new(:mouse_move, x: x, y: y, dx: 5.0, dy: 10.0) }
    incomplete = [Event.new(:key_press, x: 1), Event.new(:mouse_move, x: 50, y: 37, dx: 5.0)]
    backend.events = [*corners, *incomplete]

    top = 37
    expected = [[0.0, 0.0], [40.0, 10.0], [20.0, -top * 0.4]]
    events = window.poll_events_raw
    events.first(3).zip(expected) do |event, (x, y)|
      assert_in_delta x, event[:x]
      assert_in_delta y, event[:y], 0.5
      assert_in_delta 2.0, event[:dx]
      assert_in_delta 4.0, event[:dy], 0.1
    end
    assert_equal({ type: :key_press, x: 1 }, events[3])
    assert_equal [20.0, 5.0], events[4].values_at(:x, :dx)
  end

  test "X11 uploads the scaled picture for 32-bit and 16-bit screens" do
    uploads = [[32, 0xFF0000, 0xFF00, 0xFF], [16, 0xF800, 0x07E0, 0x001F]].map do |bits, red, green, blue|
      upload = nil
      format = { bits_per_pixel: bits, scanline_pad: 32, visual_class: 4, red_mask: red, green_mask: green, blue_mask: blue,
                 image_byte_order: :little, root_depth: 24, flush: nil }
      display = Struct.new(*format.keys).new(*format.values)
      display.define_singleton_method(:put_image) { |data:, width:, height:, **| upload = [width, height, data] }
      show_red_and_blue(RBGL::GUI::X11::Backend.allocate, :@display => display, :@window => { id: 1, gc: 2 })
      upload
    end

    assert_equal [4, 2, [0xFFFF0000, 0xFFFF0000, 0xFF0000FF, 0xFF0000FF] * 2], [*uploads[0].first(2), uploads[0][2].unpack("V*")]
    assert_equal [4, 2, [0xF800, 0xF800, 0x1F, 0x1F] * 2], [*uploads[1].first(2), uploads[1][2].unpack("v*")]
  end

  test "Wayland receives a picture that has the size of its buffer" do
    written = nil
    buffer = Object.new
    buffer.define_singleton_method(:available?) { true }
    buffer.define_singleton_method(:mark_in_use) { nil }
    buffer.define_singleton_method(:write) { |bytes| written = bytes.unpack("V*") }
    surface = Object.new
    %i[damage attach commit].each { |name| surface.define_singleton_method(name) { |*| nil } }
    connection = Struct.new(:flush).new

    show_red_and_blue(RBGL::GUI::Wayland::Backend.allocate,
                      :@connection => connection, :@window => { width: 4, height: 2, buffers: [buffer], surface: surface })

    assert_equal [0xFFFF0000, 0xFFFF0000, 0xFF0000FF, 0xFF0000FF] * 2, written
  end

  test "files have the size of the window" do
    Dir.mktmpdir do |directory|
      options = { width: 4, height: 2, resolution: [2, 1], backend: :file, output_dir: directory }
      %i[ppm bmp].each do |format|
        window = RBGL::GUI::Window.new(format: format, **options)
        window.run do |context, _delta_time|
          context.framebuffer.set_pixel(0, 0, Larb::Color.red)
          context.framebuffer.set_pixel(1, 0, Larb::Color.blue)
        end
      end

      assert_equal "P3\n4 2\n255\n#{"255 0 0 255 0 0 0 0 255 0 0 255\n" * 2}", File.read(File.join(directory, "frame_00000.ppm"))
      assert_equal [0, 0, 255, 0, 0, 255, 255, 0, 0, 255, 0, 0] * 2, File.binread(File.join(directory, "frame_00000.bmp")).bytes.drop(54)
    end
  end

  private

  def show_red_and_blue(backend, state)
    state.merge(:@width => 4, :@height => 2).each { |name, value| backend.instance_variable_set(name, value) }
    window = RBGL::GUI::Window.new(width: 4, height: 2, resolution: [2, 1], backend: backend)
    window.set_pixels([RED, BLUE].pack("N*"))
  end
end
