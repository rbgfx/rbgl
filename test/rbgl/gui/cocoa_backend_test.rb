# frozen_string_literal: true

require_relative "../../test_helper"
require "rbgl/gui/cocoa/backend"

class CocoaBackendTest < Test::Unit::TestCase
  test "metaco availability constant is namespaced" do
    assert RBGL::GUI::Cocoa.const_defined?(:METACO_AVAILABLE)
  end

  test "present returns false when no handle is available" do
    backend = RBGL::GUI::Cocoa::Backend.allocate

    assert_false backend.present(RBGL::Engine::Framebuffer.new(1, 1))
  end

  test "backend without a handle is closed" do
    backend = RBGL::GUI::Cocoa::Backend.allocate

    assert_true backend.should_close?
  end

  test "a closed window ignores everything" do
    closed = 0
    metaco = Module.new
    metaco.define_singleton_method(:window_destroy) { |_handle| closed += 1 }
    with_metaco(metaco) do |backend|
      2.times { backend.close }

      assert_equal [1, nil, true], [closed, backend.native_handle, backend.should_close?]
      assert_equal [[], true, false, false], [backend.poll_events, backend.wait_events(1), backend.fullscreen?, backend.metal_available?]
      assert_nil backend.set_pixels("\0" * 4, 1, 1)
      assert_nothing_raised do
        backend.fullscreen = true
        backend.cursor_visible = false
        backend.mouse_captured = true
      end
    end
  end

  test "events without modifiers have an empty list" do
    backend = RBGL::GUI::Cocoa::Backend.allocate
    backend.instance_variable_set(:@height, 100)
    %i[key_press key_release mouse_press mouse_release mouse_move scroll].each do |type|
      raw = { type: type, key: 0, x: 0, y: 0, button: 0, dx: 0, dy: 0 }

      assert_equal [], backend.send(:convert_event, raw).modifiers, type
      assert_equal [:shift], backend.send(:convert_event, { **raw, modifiers: [:shift] }).modifiers, type
    end
  end

  test "key mapper reads names and characters" do
    mapper = RBGL::GUI::Cocoa::KeyMapper
    { [:left] => :left, ["Q"] => :q, ["x", "Y"] => :y, ["x", ""] => :x, ["\e"] => :escape, ["Escape"] => :escape, ["x", "\e"] => :escape,
      ["F5"] => "F5", [""] => "" }.each do |arguments, key|
      assert_equal key, mapper.key(*arguments), arguments.inspect
    end
  end

  test "convert_event maps resize events" do
    backend = RBGL::GUI::Cocoa::Backend.allocate

    event = backend.send(:convert_event, { type: :resize, width: 640, height: 480 })

    assert_equal :resize, event.type
    assert_equal 640, event.width
    assert_equal 480, event.height
  end

  test "convert_event preserves scroll, modifier, and focus events" do
    backend = RBGL::GUI::Cocoa::Backend.allocate
    scroll = backend.send(:convert_event, type: :scroll, dx: 1.5, dy: -2.0, modifiers: [:shift])
    click = backend.send(:convert_event, type: :mouse_press, x: 4, y: 5, button: 0, modifiers: [:command])

    assert_equal [1.5, -2.0, [:shift]], [scroll.dx, scroll.dy, scroll.modifiers]
    assert_equal [:command], click.modifiers
    assert_equal :focus, backend.send(:convert_event, type: :focus).type
    assert_equal :blur, backend.send(:convert_event, type: :blur).type
  end

  test "convert_event names mouse buttons" do
    backend = RBGL::GUI::Cocoa::Backend.allocate
    backend.instance_variable_set(:@height, 100)
    names = %i[mouse_press mouse_release].map do |type|
      (0..3).map { |button| backend.send(:convert_event, type: type, x: 0, y: 0, button: button).button_name }
    end

    assert_equal [[:left, :right, :middle, nil]] * 2, names
  end

  test "converts Cocoa bottom-left mouse coordinates to portable top-left coordinates" do
    backend = RBGL::GUI::Cocoa::Backend.allocate
    backend.instance_variable_set(:@height, 100)
    event = backend.send(:convert_event, type: :mouse_move, x: 4.0, y: 9.0)

    assert_equal 90.0, event.y
  end

  test "convert_event normalizes Cocoa key codes" do
    backend = RBGL::GUI::Cocoa::Backend.allocate

    q_event = backend.send(:convert_event, { type: :key_press, key: 12, char: "q" })
    escape_event = backend.send(:convert_event, { type: :key_release, key: 53 })

    assert_equal :q, q_event.key
    assert_equal 12, q_event.keycode
    assert_equal :escape, escape_event.key
  end

  test "key mapper handles characterless key releases" do
    backend = RBGL::GUI::Cocoa::Backend.allocate

    events = {
      0 => :a,
      36 => :enter,
      49 => :space,
      56 => :left_shift,
      115 => :home,
      123 => :left,
      126 => :up
    }.map do |keycode, key|
      [backend.send(:convert_event, { type: :key_release, key: keycode }), key]
    end

    events.each { |event, key| assert_equal key, event.key }
  end

  test "full screen and cursor settings reach metaco and refresh the framebuffer size" do
    calls = []
    metaco = Module.new
    metaco.define_singleton_method(:window_set_fullscreen) { |_handle, value| calls << [:fullscreen, value] }
    metaco.define_singleton_method(:window_fullscreen?) { |_handle| calls.include?([:fullscreen, true]) }
    metaco.define_singleton_method(:window_set_cursor_visible) { |_handle, value| calls << [:cursor, value] }
    metaco.define_singleton_method(:framebuffer_size) { |_handle| [4, 2] }
    metaco.define_singleton_method(:set_pixels) { |_handle, bytes, width, height| calls << [bytes.bytesize, width, height] }
    metaco.define_singleton_method(:present) { |_handle| nil }

    with_metaco(metaco) do |backend|
      backend.cursor_visible = false
      assert_false backend.fullscreen?
      backend.fullscreen = true
      assert_true backend.fullscreen?
      backend.set_pixels("\0" * 8, 2, 1)
    end

    assert_equal [[:cursor, false], [:fullscreen, true], [32, 4, 2]], calls
  end

  test "a frame is given to metaco and shown" do
    calls = []
    metaco = Module.new
    metaco.define_singleton_method(:framebuffer_size) { |_handle| [2, 1] }
    metaco.define_singleton_method(:set_pixels) { |_handle, *arguments| calls << arguments }
    metaco.define_singleton_method(:present) { |_handle| calls << :present }

    with_metaco(metaco) do |backend|
      backend.resize(2, 1)
      framebuffer = RBGL::Engine::Framebuffer.new(2, 1)
      framebuffer.set_pixel(1, 0, Larb::Color.red)

      assert_true backend.present(framebuffer)
    end
    assert_equal [[[0, 0, 0, 255, 255, 0, 0, 255].pack("C*"), 2, 1], :present], calls
  end

  test "an older metaco reports the missing window settings" do
    with_metaco(Module.new) do |backend|
      assert_false backend.fullscreen?
      errors = [-> { backend.fullscreen = true }, -> { backend.cursor_visible = false }].map do |setting|
        assert_raise(RBGL::GUI::BackendUnavailable, &setting).message
      end
      assert_equal ["Full screen", "Hiding the cursor"].map { |name| "#{name} requires a metaco version newer than 0.3.0" }, errors
    end
  end

  test "a captured mouse of a window reaches metaco and reports its movement" do
    calls = []
    metaco = Module.new
    metaco.define_singleton_method(:window_set_mouse_captured) { |_handle, value| calls << value }
    metaco.define_singleton_method(:poll_events) do |_handle|
      [{ type: :mouse_move, x: 4.0, y: 9.0, dx: 2.0, dy: 3.0 }, { type: :mouse_move, x: 4.0, y: 9.0, dx: 1.0, dy: 0.0 }]
    end

    with_metaco(metaco) do |backend|
      window = RBGL::GUI::Window.new(width: 1, height: 1, backend: backend)
      assert_equal [true, false], [window.mouse_capture_available?, window.mouse_captured?]
      window.mouse_captured = true
      assert_true window.mouse_captured?
      window.poll_events_raw
      assert_equal [3.0, -3.0], window.mouse_delta
      window.mouse_captured = false
      assert_false window.mouse_captured?
    end
    assert_equal [true, false], calls
  end

  test "capturing the mouse fails clearly with an older metaco and on other backends" do
    with_metaco(Module.new) do |cocoa|
      [cocoa, RBGL::GUI::Backend.new(1, 1)].each do |backend|
        window = RBGL::GUI::Window.new(width: 1, height: 1, backend: backend)
        assert_false window.mouse_capture_available?
        assert_raise(RBGL::GUI::BackendUnavailable) { window.mouse_captured = true }
        assert_false window.mouse_captured?
      end
    end
  end

  test "the clipboard of a window reaches metaco" do
    text = nil
    metaco = Module.new
    metaco.define_singleton_method(:clipboard_text) { text }
    metaco.define_singleton_method(:clipboard_text=) { |value| text = value }

    with_metaco(metaco) do |backend|
      window = RBGL::GUI::Window.new(width: 1, height: 1, backend: backend)
      assert_true window.clipboard_available?
      assert_nil window.clipboard_text
      window.clipboard_text = "copied"
      assert_equal ["copied", "copied"], [text, window.clipboard_text]
    end
  end

  test "the clipboard fails clearly with an older metaco and on other backends" do
    with_metaco(Module.new) do |cocoa|
      [cocoa, RBGL::GUI::Backend.new(1, 1)].each do |backend|
        window = RBGL::GUI::Window.new(width: 1, height: 1, backend: backend)
        assert_false window.clipboard_available?
        assert_raise(RBGL::GUI::BackendUnavailable) { window.clipboard_text }
        assert_raise(RBGL::GUI::BackendUnavailable) { window.clipboard_text = "copied" }
      end
    end
  end

  test "files dropped on a window reach its handlers" do
    drops = []
    metaco = Module.new
    metaco.define_singleton_method(:poll_events) { |_handle| [{ type: :file_drop, paths: ["/tmp/a b.png", "/tmp/あ"], x: 4.0, y: 9.0 }] }

    with_metaco(metaco) do |backend|
      backend.instance_variable_set(:@height, 100)
      window = RBGL::GUI::Window.new(width: 1, height: 1, backend: backend)
      window.on(:file_drop) { |event| drops << [event.paths, event.x, event.y] }
      window.send(:process_events)
    end

    assert_equal [[["/tmp/a b.png", "/tmp/あ"], 4.0, 90.0]], drops
  end

  test "wait_events sleeps in metaco and keeps the events for poll_events" do
    results = [[], [], [{ type: :key_press, key: 0 }], [{ type: :key_release, key: 0 }]]
    timeouts = []
    closed = false
    metaco = Module.new
    metaco.define_singleton_method(:poll_events) do |*_handle, **options|
      timeouts << options[:timeout]
      results.shift || []
    end
    metaco.define_singleton_method(:should_close?) { |_handle| closed }

    with_metaco(metaco) do |backend|
      assert_true backend.wait_events
      assert_equal [0, nil, nil], timeouts
      assert_equal %i[key_press key_release], backend.poll_events.map(&:type)
      assert_empty backend.poll_events
      assert_false backend.wait_events(0)
      closed = true
      assert_true backend.wait_events
    end
  end

  test "wait_events pauses for a frame with a metaco that cannot wait" do
    metaco = Module.new
    metaco.define_singleton_method(:poll_events) { |_handle| [{ type: :focus }] }

    with_metaco(metaco) do |backend|
      assert_true backend.wait_events
      assert_equal [:focus], backend.poll_events.map(&:type)
    end
  end

  test "pixels scale to the framebuffer size with nearest sampling" do
    backend = RBGL::GUI::Cocoa::Backend.allocate
    a, b, c, d = %w[aaaa bbbb cccc dddd]

    assert_equal [a, a, a, b, b, c, c, c, d, d].join, backend.send(:scale_pixels, [a, b, c, d].join, 2, 2, 5, 2)
    assert_equal [a, a, a, a, b, b].join, backend.send(:scale_pixels, [a, b].join, 1, 2, 2, 3)
    assert_equal [a, c].join, backend.send(:scale_pixels, [a, b, c, d].join, 2, 2, 1, 2)
  end

  test "a still picture is presented every time, and a changed one or a new size is scaled again" do
    size = [4, 2]
    sent = []
    metaco = Module.new
    metaco.define_singleton_method(:set_pixels) { |_handle, bytes, width, height| sent << [bytes.unpack("N*"), width, height] }
    metaco.define_singleton_method(:present) { |_handle| nil }
    metaco.define_singleton_method(:framebuffer_size) { |_handle| size }

    with_metaco(metaco) do |backend|
      framebuffer = RBGL::Engine::Framebuffer.new(2, 1)
      backend.resize(2, 1)
      2.times { backend.present(framebuffer) }
      framebuffer.set_pixel(1, 0, Larb::Color.red)
      backend.present(framebuffer)
      size = [2, 4]
      backend.resize(2, 1)
      backend.present(framebuffer)
      size = [4, 2]
      backend.resize(2, 1)
      rgba = "\0\0\0\xFF".b * 2
      backend.set_pixels(rgba, 2, 1)
      rgba.setbyte(0, 0xFF)
      backend.set_pixels(rgba, 2, 1)
    end

    black = 0x000000FF
    red = 0xFF0000FF
    assert_equal [
      [[black] * 8, 4, 2], [[black] * 8, 4, 2], [[black, black, red, red] * 2, 4, 2], [[black, red] * 4, 2, 4],
      [[black] * 8, 4, 2], [[red, red, black, black] * 2, 4, 2]
    ], sent
  end

  test "a fixed resolution scales once to the framebuffer and points in its own pixels" do
    sent = []
    events = [{ type: :resize, width: 8, height: 4 }, { type: :mouse_move, x: 6.0, y: 1.0, dx: 2.0, dy: 2.0 }]
    metaco = Module.new
    metaco.define_singleton_method(:poll_events) { |_handle| events.shift(2) }
    metaco.define_singleton_method(:framebuffer_size) { |_handle| [16, 8] }
    metaco.define_singleton_method(:set_pixels) { |_handle, bytes, width, height| sent << [bytes.unpack("N*"), width, height] }
    metaco.define_singleton_method(:present) { |_handle| nil }
    metaco.define_singleton_method(:should_close?) { |_handle| false }

    with_metaco(metaco) do |backend|
      window = RBGL::GUI::Window.new(width: 2, height: 2, resolution: [2, 2], backend: backend)
      window.step { |context, _time| context.framebuffer.set_pixel(1, 1, Larb::Color.red) }
      # The picture covers the points 2 to 5 of the 8 in a row.
      assert_equal [[2.0, 1.0], [1.0, -1.0]], [window.mouse_position, window.mouse_delta]
    end

    top = [0x000000FF] * 16
    bottom = [*[0x000000FF] * 8, *[0xFF0000FF] * 4, *[0x000000FF] * 4]
    assert_equal [[top * 4 + bottom * 4, 16, 8]], sent
  end

  test "key mapper preserves unknown Cocoa key codes" do
    assert_equal 999, RBGL::GUI::Cocoa::KeyMapper.key(999)
  end

  private

  def with_metaco(replacement)
    # RLSL registers an autoload, which fails where metaco is not installed.
    autoload_path = Object.autoload?(:Metaco)
    original = Object.const_get(:Metaco) if autoload_path.nil? && Object.const_defined?(:Metaco)
    Object.send(:remove_const, :Metaco) if autoload_path || original
    Object.const_set(:Metaco, replacement)
    backend = RBGL::GUI::Cocoa::Backend.allocate
    backend.instance_variable_set(:@handle, Object.new)
    yield backend
  ensure
    Object.send(:remove_const, :Metaco)
    Object.const_set(:Metaco, original) if original
    Object.autoload(:Metaco, autoload_path) if autoload_path
  end
end
