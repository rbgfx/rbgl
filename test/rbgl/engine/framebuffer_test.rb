# frozen_string_literal: true

require_relative "../../test_helper"
require "pathname"
require "tmpdir"

class FramebufferTest < Test::Unit::TestCase
  test "builds a framebuffer from RGBA bytes" do
    framebuffer = RBGL::Engine::Framebuffer.from_rgba_bytes(2, 1, "\xFF\x00\x80\xFF\x00\xFF\x00\x40")

    assert_equal [255, 0, 128, 255, 0, 255, 0, 64], framebuffer.to_rgba_bytes.bytes
    assert_raise(FrozenError) { framebuffer.get_pixel(0, 0).r = 0.0 }
  end

  test "rejects malformed RGBA buffers" do
    error = assert_raise(ArgumentError) { RBGL::Engine::Framebuffer.from_rgba_bytes(2, 1, "short") }

    assert_includes error.message, "expected 8"
  end

  setup do
    @fb = RBGL::Engine::Framebuffer.new(10, 10)
  end

  test "initializes with width and height" do
    assert_equal 10, @fb.width
    assert_equal 10, @fb.height
  end

  test "color_buffer is initialized with black" do
    assert_equal 100, @fb.color_buffer.size
    assert_kind_of Larb::Color, @fb.color_buffer[0]
  end

  test "stores framebuffer pixels as packed AARRGGBB integers" do
    @fb.set_pixel(0, 0, Larb::Color.new(1.0, 0.5, 0.0, 1.0))

    assert_equal 0xFFFF8000, @fb.each_packed_pixel.first
    assert_kind_of Integer, @fb.instance_variable_get(:@pixels).first
  end

  test "depth_buffer is initialized with infinity" do
    assert_equal 100, @fb.depth_buffer.size
    assert_equal Float::INFINITY, @fb.depth_buffer[0]
  end

  test "resize updates dimensions and clears buffers" do
    @fb.set_pixel(1, 1, Larb::Color.white)
    @fb.set_depth(1, 1, 0.5)

    @fb.resize(4, 3)

    assert_equal 4, @fb.width
    assert_equal 3, @fb.height
    assert_equal 12, @fb.color_buffer.size
    assert_equal 12, @fb.depth_buffer.size
    assert_equal Float::INFINITY, @fb.get_depth(0, 0)
    assert_equal 0.0, @fb.get_pixel(0, 0).r
  end

  test "rejects invalid dimensions without changing existing buffers" do
    original_pixels = @fb.to_rgba_bytes
    original_depth = @fb.depth_buffer.dup

    [[0, 1], [-1, 1], [1.5, 1]].each do |width, height|
      assert_raise(ArgumentError) { @fb.resize(width, height) }
    end

    assert_equal [10, 10], [@fb.width, @fb.height]
    assert_equal original_pixels, @fb.to_rgba_bytes
    assert_equal original_depth, @fb.depth_buffer
    assert_raise(ArgumentError) { RBGL::Engine::Framebuffer.new(-2, -2) }
  end

  test "get_pixel returns color at position" do
    color = @fb.get_pixel(0, 0)
    assert_kind_of Larb::Color, color
  end

  test "get_pixel returns nil for out of bounds" do
    assert_nil @fb.get_pixel(-1, 0)
    assert_nil @fb.get_pixel(0, -1)
    assert_nil @fb.get_pixel(10, 0)
    assert_nil @fb.get_pixel(0, 10)
  end

  test "set_pixel sets color at position" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @fb.set_pixel(5, 5, red)
    assert_equal red.to_a, @fb.get_pixel(5, 5).to_a
  end

  test "set_pixel ignores out of bounds" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @fb.set_pixel(-1, 0, red)
    @fb.set_pixel(10, 0, red)
  end

  test "get_depth returns depth at position" do
    assert_equal Float::INFINITY, @fb.get_depth(0, 0)
  end

  test "get_depth returns infinity for out of bounds" do
    assert_equal Float::INFINITY, @fb.get_depth(-1, 0)
    assert_equal Float::INFINITY, @fb.get_depth(10, 0)
  end

  test "set_depth sets depth at position" do
    @fb.set_depth(5, 5, 0.5)
    assert_equal 0.5, @fb.get_depth(5, 5)
  end

  test "set_depth ignores out of bounds" do
    @fb.set_depth(-1, 0, 0.5)
    @fb.set_depth(10, 0, 0.5)
  end

  test "write_pixel writes color and depth" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    result = @fb.write_pixel(5, 5, red, 0.5)
    assert_true result
    assert_equal red.to_a, @fb.get_pixel(5, 5).to_a
    assert_equal 0.5, @fb.get_depth(5, 5)
  end

  test "write_pixel respects depth test" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    blue = Larb::Color.new(0.0, 0.0, 1.0, 1.0)

    @fb.write_pixel(5, 5, red, 0.5)
    result = @fb.write_pixel(5, 5, blue, 0.6)
    assert_false result
    assert_equal red.to_a, @fb.get_pixel(5, 5).to_a
  end

  test "write_pixel rejects non-finite fragment depth" do
    red = Larb::Color.red
    blue = Larb::Color.blue
    @fb.write_pixel(5, 5, red, 0.1)

    assert_false @fb.write_pixel(5, 5, blue, Float::NAN, depth_test: false)

    assert_equal red.to_a, @fb.get_pixel(5, 5).to_a
    assert_equal 0.1, @fb.get_depth(5, 5)
  end

  test "write_pixel saturates non-finite color components" do
    color = Larb::Color.new(Float::INFINITY, -Float::INFINITY, Float::NAN, 1.0)

    %i[none alpha].each do |blend_mode|
      @fb.clear(color: Larb::Color.white)
      assert_true @fb.write_pixel(5, 5, color, 0.5, blend_mode: blend_mode)
      assert_equal [1.0, 0.0, 0.0, 1.0], @fb.get_pixel(5, 5).to_a
    end
  end

  test "write_pixel can disable depth test" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    blue = Larb::Color.new(0.0, 0.0, 1.0, 1.0)

    @fb.write_pixel(5, 5, red, 0.5)
    result = @fb.write_pixel(5, 5, blue, 0.6, depth_test: false)
    assert_true result
    assert_equal blue.to_a, @fb.get_pixel(5, 5).to_a
  end

  test "write_pixel can disable depth write" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)

    result = @fb.write_pixel(5, 5, red, 0.5, depth_write: false)

    assert_true result
    assert_equal red.to_a, @fb.get_pixel(5, 5).to_a
    assert_equal Float::INFINITY, @fb.get_depth(5, 5)
  end

  test "blending on a transparent pixel keeps the color" do
    @fb.clear(color: Larb::Color.transparent)
    %i[alpha add].each_with_index do |blend_mode, x|
      @fb.write_pixel(x, 0, Larb::Color.new(1.0, 0.2, 0.0, 0.4), 0.5, blend_mode: blend_mode)

      assert_equal [255, 51, 0, 102], @fb.get_pixel(x, 0).to_bytes
    end
  end

  test "alpha blending weighs a translucent background by its alpha" do
    @fb.clear(color: Larb::Color.new(0.0, 0.0, 1.0, 0.4))
    @fb.write_pixel(0, 0, Larb::Color.new(1.0, 0.0, 0.0, 0.5), 0.5, blend_mode: :alpha)
    @fb.write_pixel(1, 0, Larb::Color.new(1.0, 0.0, 0.0, 0.0), 0.5, blend_mode: :alpha)

    assert_equal [182, 0, 73, 179], @fb.get_pixel(0, 0).to_bytes
    assert_equal [0, 0, 255, 102], @fb.get_pixel(1, 0).to_bytes
  end

  test "additive blending brightens the existing color" do
    @fb.clear(color: Larb::Color.new(0.2, 0.4, 0.8, 1.0))
    2.times { @fb.write_pixel(0, 0, Larb::Color.new(0.4, 0.0, 1.0, 0.5), 0.5, depth_test: false, blend_mode: :add) }

    assert_equal [153, 102, 255, 255], @fb.get_pixel(0, 0).to_bytes
  end

  test "write_pixel can alpha blend with existing color" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    blue = Larb::Color.new(0.0, 0.0, 1.0, 0.5)

    @fb.write_pixel(5, 5, red, 0.5)
    @fb.write_pixel(5, 5, blue, 0.4, blend_mode: :alpha)

    color = @fb.get_pixel(5, 5)
    assert_in_delta 0.5, color.r, 1.0 / 255
    assert_in_delta 0.0, color.g, 0.001
    assert_in_delta 0.5, color.b, 1.0 / 255
    assert_in_delta 1.0, color.a, 0.001
  end

  test "write_pixel returns false for out of bounds" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    assert_false @fb.write_pixel(-1, 0, red, 0.5)
    assert_false @fb.write_pixel(10, 0, red, 0.5)
  end

  test "clear resets color and depth buffers" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @fb.set_pixel(5, 5, red)
    @fb.set_depth(5, 5, 0.5)

    @fb.clear

    assert_equal 0.0, @fb.get_pixel(5, 5).r
    assert_equal Float::INFINITY, @fb.get_depth(5, 5)
  end

  test "clear accepts custom color and depth" do
    white = Larb::Color.new(1.0, 1.0, 1.0, 1.0)
    @fb.clear(color: white, depth: 1.0)

    assert_equal 1.0, @fb.get_pixel(0, 0).r
    assert_equal 1.0, @fb.get_depth(0, 0)
  end

  test "clear returns independent immutable color views" do
    red = Larb::Color.red
    @fb.clear(color: red)

    assert_raise(FrozenError) { @fb.get_pixel(0, 0).r = 0.25 }
    assert_not_same @fb.get_pixel(0, 0), @fb.get_pixel(1, 0)
    assert_not_same red, @fb.get_pixel(0, 0)
  end

  test "pixel writes do not retain caller-owned color objects" do
    color = Larb::Color.red
    @fb.set_pixel(0, 0, color)
    @fb.write_pixel(1, 0, color, 0.0)

    color.r = 0.25

    assert_in_delta 1.0, @fb.get_pixel(0, 0).r, 0.001
    assert_in_delta 1.0, @fb.get_pixel(1, 0).r, 0.001
    assert_true @fb.get_pixel(0, 0).frozen?
    assert_true @fb.get_pixel(1, 0).frozen?
  end

  test "clear_color only clears color buffer" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @fb.set_depth(5, 5, 0.5)
    @fb.clear_color(red)

    assert_equal 1.0, @fb.get_pixel(0, 0).r
    assert_equal 0.5, @fb.get_depth(5, 5)
  end

  test "clear_depth only clears depth buffer" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @fb.set_pixel(5, 5, red)
    @fb.clear_depth(1.0)

    assert_equal 1.0, @fb.get_pixel(5, 5).r
    assert_equal 1.0, @fb.get_depth(0, 0)
  end

  test "rejects NaN depth values before they poison drawing" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)

    assert_raise(ArgumentError) { @fb.set_depth(0, 0, Float::NAN) }
    assert_raise(ArgumentError) { @fb.clear_depth(Float::NAN) }
    assert_raise(ArgumentError) { @fb.clear(color: red, depth: Float::NAN) }

    assert_equal Float::INFINITY, @fb.get_depth(0, 0)
    assert_equal Larb::Color.black, @fb.get_pixel(0, 0)
    assert_true @fb.write_pixel(0, 0, red, 0.5)
  end

  test "to_ppm generates valid PPM header" do
    ppm = @fb.to_ppm
    lines = ppm.lines
    assert_equal "P3\n", lines[0]
    assert_equal "10 10\n", lines[1]
    assert_equal "255\n", lines[2]
  end

  test "to_ppm_binary generates valid binary PPM" do
    ppm = @fb.to_ppm_binary
    assert ppm.start_with?("P6\n10 10\n255\n")
  end

  test "downsample averages the colors of each block" do
    rows = [
      [0xFF000000, 0xFFFFFFFF, 0xFF0A141E, 0xFF0A141E],
      [0xFF000000, 0xFFFFFFFF, 0xFF0A141E, 0xFF0A141F]
    ]
    fb = RBGL::Engine::Framebuffer.from_bgra_bytes(4, 2, rows.flatten.pack("V*"))

    half = fb.downsample
    assert_equal [2, 1], [half.width, half.height]
    assert_equal [0xFF808080, 0xFF0A141E], half.to_bgra_bytes.unpack("V*")
    assert_equal fb.to_bgra_bytes, fb.downsample(1).to_bgra_bytes
    assert_equal rows.flatten, fb.to_bgra_bytes.unpack("V*")

    tall = RBGL::Engine::Framebuffer.from_bgra_bytes(3, 6, ([0xFF000000] * 9 + [0xFF0000FF] * 9).pack("V*"))
    assert_equal [0xFF000000, 0xFF0000FF], tall.downsample(3).to_bgra_bytes.unpack("V*")
  end

  test "downsample keeps the color of an edge next to transparent pixels" do
    pixels = [0xFFFF0000, 0x00000000, 0x00FFFFFF, 0xFFFF0000, 0x00123456, 0, 0, 0]
    fb = RBGL::Engine::Framebuffer.from_bgra_bytes(2, 4, pixels.pack("V*"))

    assert_equal [0x80FF0000, 0], fb.downsample.to_bgra_bytes.unpack("V*")
  end

  test "downsample rounds the average of opaque pixels, and keeps blocks of one color" do
    random = Random.new(1)
    [2, 3].each do |factor|
      pixels = Array.new(factor * factor) { [random.rand(256), random.rand(256), random.rand(256), 255] }
      expected = pixels.transpose.map { |values| (values.sum / values.length.to_f).round }
      fb = RBGL::Engine::Framebuffer.from_rgba_bytes(factor, factor, pixels.flatten.pack("C*"))
      assert_equal expected, fb.downsample(factor).to_rgba_bytes.bytes
    end

    { [9, 8, 7, 100] => [9, 8, 7, 100], [9, 8, 7, 0] => [0, 0, 0, 0] }.each do |color, expected|
      fb = RBGL::Engine::Framebuffer.from_rgba_bytes(2, 2, (color * 4).pack("C*"))
      assert_equal expected, fb.downsample.to_rgba_bytes.bytes
    end
  end

  test "downsample rejects factors that do not divide the image" do
    [0, -1, 1.5, "2", nil].each { |factor| assert_raise(ArgumentError) { @fb.downsample(factor) } }
    error = assert_raise(ArgumentError) { @fb.downsample(3) }
    assert_equal "Cannot downsample 10x10 by 3: both sides must be multiples of it", error.message
  end

  test "write saves the format that the extension names" do
    @fb.set_pixel(3, 0, Larb::Color.new(1.0, 0.0, 0.0, 1.0))
    Dir.mktmpdir do |directory|
      ppm, bmp, png = %w[a.ppm a.bmp a.PNG].map { |name| File.join(directory, name) }
      [ppm, bmp, Pathname(png)].each { |path| assert_same @fb, @fb.write(path) }

      assert_equal @fb.to_ppm_binary, File.binread(ppm)
      assert_equal "BM", File.binread(bmp, 2)
      assert_equal @fb.to_rgba_bytes, Tessel.read(png).bytes
    end
  end

  test "write saves JPEG files with tessel 0.5.0 or newer" do
    require "tessel"
    Dir.mktmpdir do |directory|
      %w[a.jpg a.JPEG].each do |name|
        path = File.join(directory, name)
        if defined?(Tessel::JPEG)
          @fb.write(path)
          assert_equal [@fb.width, @fb.height], [Tessel.read(path).width, Tessel.read(path).height]
          assert_equal "\xFF\xD8".b, File.binread(path, 2)
        else
          error = assert_raise(ArgumentError) { @fb.write(path) }
          assert_equal "format: :jpg requires tessel 0.5.0 or newer", error.message
        end
      end
    end
  end

  test "write rejects other extensions" do
    %w[shot.webp shot].each do |path|
      error = assert_raise(ArgumentError) { @fb.write(path) }
      assert_includes error.message, "Cannot save #{path}"
    end
  end

  test "to_rgba_bytes generates RGBA byte array" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 0.5)
    @fb.set_pixel(0, 0, red)
    bytes = @fb.to_rgba_bytes
    unpacked = bytes.unpack("C*")

    assert_equal 400, bytes.bytesize
    assert_equal [255, 0, 0, 128], unpacked[0, 4]
  end

  test "to_rgba_bytes keeps a translucent pixel at any position" do
    4.times do |index|
      rgba = [255, 0, 128, 255] * 4
      rgba[(index * 4) + 3] = 7

      assert_equal rgba, RBGL::Engine::Framebuffer.from_rgba_bytes(2, 2, rgba.pack("C*")).to_rgba_bytes.bytes
    end
  end

  test "to_bgra_bytes generates BGRA byte array" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @fb.set_pixel(0, 0, red)
    bytes = @fb.to_bgra_bytes.unpack("C*")

    # BGRA format: B=0, G=0, R=255, A=255
    assert_equal 0, bytes[0]
    assert_equal 0, bytes[1]
    assert_equal 255, bytes[2]
    assert_equal 255, bytes[3]
  end

  test "converted bytes follow every way to change a pixel" do
    red = Larb::Color.red
    glass = Larb::Color.rgba(0.0, 1.0, 0.0, 0.5)
    context = RBGL::Engine::Context.new(width: 4, height: 4)
    context.bind_pipeline(
      RBGL::Engine::Pipeline.create do
        vertex { |input, _uniforms, output| output.position = input.position.to_vec4 }
        fragment { |_input, _uniforms, output| output.color = Larb::Color.blue }
      end.tap { |pipeline| pipeline.cull_mode = :none }
    )
    corners = [[-0.5, -0.5], [0.5, -0.5], [-0.5, 0.5]].map { |x, y| { position: Larb::Vec3[x, y, 0] } }
    context.bind_vertex_buffer(RBGL::Engine::VertexBuffer.from_array(RBGL::Engine::VertexLayout.position_only, corners))
    context.bind_index_buffer(RBGL::Engine::IndexBuffer.new([0, 1, 2]))
    fb = context.framebuffer
    shared = fb.dup

    {
      "set_pixel" => -> { fb.set_pixel(3, 3, red) },
      "write_pixel" => -> { fb.write_pixel(3, 3, red, 0.5) },
      "blended write_pixel" => -> { fb.write_pixel(3, 3, glass, 0.5, blend_mode: :alpha) },
      "clear" => -> { fb.clear(color: red) },
      "clear_color" => -> { fb.clear_color(glass) },
      "context clear" => -> { context.clear(color: red) },
      "triangles" => -> { context.draw_arrays(:triangles, 0, 3) },
      "indexed triangles" => -> { context.draw_elements(:triangles, 3) },
      "lines" => -> { context.draw_arrays(:lines, 0, 2) },
      "points" => -> { context.draw_arrays(:points, 0, 1) },
      "a copy that shares the pixels" => -> { shared.set_pixel(3, 3, red) },
      "the pixel array" => -> { fb.instance_variable_get(:@pixels)[15] = 0xFF010203 }
    }.each do |name, change|
      fb.clear
      %i[to_rgba_bytes to_bgra_bytes].each do |format|
        fb.clear
        before = fb.public_send(format)
        assert_equal before, fb.public_send(format), name
        change.call
        rgba = fb.color_buffer.flat_map { |color| color.to_a.map { |value| (value * 255).round } }
        expected = format == :to_rgba_bytes ? rgba : rgba.each_slice(4).flat_map { |r, g, b, a| [b, g, r, a] }
        assert_not_equal before, fb.public_send(format), name
        assert_equal expected, fb.public_send(format).bytes, name
      end
    end

    fb.clear(color: red)
    fb.to_rgba_bytes
    context.resize(width: 2, height: 8)
    assert_equal [0, 0, 0, 255] * 16, fb.to_rgba_bytes.bytes
  end

  test "converted bytes belong to the caller" do
    bytes = @fb.to_rgba_bytes
    bytes.clear
    @fb.to_rgba_bytes.setbyte(0, 9)

    assert_equal [0, 0, 0, 255] * 100, @fb.to_rgba_bytes.bytes
    assert_equal 400, @fb.freeze.to_bgra_bytes.bytesize
  end
end
