# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"

# What happens exactly at the borders of images, depths, and value ranges.
class BordersTest < Test::Unit::TestCase
  include RBGL::Engine
  include RBGL::Engine::ShaderBuiltins

  RED = Larb::Color.new(1, 0, 0, 1)
  GREEN = Larb::Color.new(0, 1, 0, 1)
  OUTSIDE = [[-1, 1], [3, 0], [1, -1], [0, 2]].freeze

  test "pixels next to the image are not part of it" do
    framebuffer = Framebuffer.new(3, 2)
    framebuffer.clear(depth: 0.5)
    before = framebuffer.to_rgba_bytes
    OUTSIDE.each do |x, y|
      framebuffer.set_pixel(x, y, RED)
      framebuffer.set_depth(x, y, 0.25)
      assert_equal [nil, Float::INFINITY, false], [framebuffer.get_pixel(x, y), framebuffer.get_depth(x, y), framebuffer.write_pixel(x, y, RED, 0.1)]
    end

    assert_equal before, framebuffer.to_rgba_bytes
    assert_equal [0.5] * 6, framebuffer.depth_buffer.to_a
    assert_equal 6, framebuffer.to_rgba_bytes.bytesize / 4
  end

  test "of two pixels at the same depth the first one stays" do
    framebuffer = Framebuffer.new(1, 1)

    assert_equal [true, false], [framebuffer.write_pixel(0, 0, RED, 0.5), framebuffer.write_pixel(0, 0, GREEN, 0.5)]
    assert_equal RED.to_a, framebuffer.get_pixel(0, 0).to_a
  end

  test "clear_area clears colors and depths of the same pixels" do
    framebuffer = Framebuffer.new(4, 3)
    framebuffer.clear(color: GREEN, depth: 0.5)
    framebuffer.clear_area(x: 1, y: -1, width: 2, height: 3, color: RED, depth: 0.25)

    cleared = [[1, 0], [2, 0], [1, 1], [2, 1]]
    3.times do |y|
      4.times do |x|
        expected = cleared.include?([x, y]) ? [RED.to_a, 0.25] : [GREEN.to_a, 0.5]
        assert_equal expected, [framebuffer.get_pixel(x, y).to_a, framebuffer.get_depth(x, y)], "#{x}, #{y}"
      end
    end
  end

  test "downsample needs both sides to be multiples of the factor" do
    assert_raise_message(/4x3 by 2/) { Framebuffer.new(4, 3).downsample(2) }
    assert_raise_message(/3x4 by 2/) { Framebuffer.new(3, 4).downsample(2) }
  end

  test "downsample keeps nearly transparent pixels and clears transparent ones" do
    { 0x01000000 => [0, 0, 0, 1], 0x00FFFFFF => [0, 0, 0, 0] }.each do |pixel, bytes|
      framebuffer = Framebuffer.from_bgra_bytes(2, 2, [pixel].pack("V") * 4)

      assert_equal bytes, framebuffer.downsample(2).to_rgba_bytes.bytes
    end
  end

  test "drawing nothing is allowed" do
    context = Context.new(width: 4, height: 4)
    context.bind_pipeline(red_pipeline)
    context.bind_vertex_buffer(VertexBuffer.from_array(VertexLayout.new { attribute :position, 3 }, [{ position: [0, 0, 0] }]))

    assert_nothing_raised { context.draw_arrays(:points, 0, 0) }
    assert_nothing_raised { context.draw_arrays(:points, 1, 0) }
    [[-1, 1], [0, -1], [0, 1.0], [0.0, 1]].each do |offset, count|
      assert_raise_message(/non-negative Integers/) { context.draw_arrays(:points, offset, count) }
    end
  end

  test "culling hides the edges of a triangle without an area" do
    { none: true, back: false, front: false }.each do |cull_mode, visible|
      context = Context.new(width: 5, height: 5)
      context.clear(color: Larb::Color.black)
      pipeline = red_pipeline
      pipeline.cull_mode = cull_mode
      pipeline.wireframe = true
      context.bind_pipeline(pipeline)
      corners = [[-1, 0, 0], [0, 0, 0], [0.9, 0, 0]].map { |position| { position: position } }
      context.bind_vertex_buffer(VertexBuffer.from_array(VertexLayout.new { attribute :position, 3 }, corners))
      context.draw_arrays(:triangles, 0, 3)

      assert_equal visible, context.framebuffer.get_pixel(2, 2).r == 1.0, cull_mode
    end
  end

  def red_pipeline
    Pipeline.create do
      vertex { |input, _uniforms, output| output.position = input[:position] }
      fragment { |_input, _uniforms, output| output.color = RED }
    end
  end

  test "triangles end at the near and at the far plane" do
    { near: -1, far: 1 }.each do |plane, sign|
      context = Context.new(width: 20, height: 20)
      context.clear(color: Larb::Color.black)
      pipeline = red_pipeline
      pipeline.cull_mode = :none
      context.bind_pipeline(pipeline)
      # The depth grows from 0 on the left to twice the depth of the plane on the right.
      corners = [[-1, -1, 0], [1, -1, 2 * sign], [1, 1, 2 * sign], [-1, -1, 0], [1, 1, 2 * sign], [-1, 1, 0]]
      context.bind_vertex_buffer(VertexBuffer.from_array(VertexLayout.new { attribute :position, 3 }, corners.map { |position| { position: position } }))
      context.draw_arrays(:triangles, 0, 6)

      row = Array.new(20) { |x| context.framebuffer.get_pixel(x, 10).r }
      assert_equal ([1.0] * 10) + ([0.0] * 10), row, plane
    end
  end

  test "triangles are cut at each side of the image" do
    clipper = ClipSpaceClipper.new
    [[-3, 0], [3, 0], [0, -3], [0, 3]].each do |x, y|
      corners = [[x, y], [-0.5, -0.5], [0.5, 0.5]].map { |corner| ShaderIO.new(position: Larb::Vec4.new(*corner, 0, 1)) }
      triangles = clipper.clip(*corners)
      places = triangles.flatten.flat_map { |vertex| [vertex[:position].x, vertex[:position].y] }

      assert_equal 2, triangles.length
      assert_in_delta 1.0, places.map(&:abs).max
    end
  end

  test "lines run in every direction" do
    [[0, 0], [4, 0], [4, 4], [0, 4], [2, 0], [2, 4], [0, 2], [4, 2]].each do |x, y|
      framebuffer = Framebuffer.new(5, 5)
      framebuffer.clear
      corners = [[2, 2], [x, y]].map { |px, py| ShaderIO.new(position: Larb::Vec3.new((px + 0.5) / 2.5 - 1, 1 - (py + 0.5) / 2.5, 0)) }
      shader = FragmentShader.new { |_input, _uniforms, output| output.color = RED }
      Rasterizer.new(framebuffer).rasterize_line(*corners, shader, Uniforms.new)
      step_x, step_y = x <=> 2, y <=> 2
      drawn = [*0..4].product([*0..4]).select { |px, py| framebuffer.get_pixel(px, py).r == 1.0 }

      assert_equal Array.new(3) { |i| [2 + (i * step_x), 2 + (i * step_y)] }.sort, drawn
    end
  end

  test "texels next to the texture are not part of it" do
    texture = Texture.solid(3, 2, GREEN)
    OUTSIDE.each { |x, y| texture.set_pixel(x, y, RED) }

    assert_equal [GREEN.to_a] * 6, texture.data.map(&:to_a)
  end

  test "bytes keep their exact values" do
    texture = Texture.from_rgba_bytes(1, 1, [1, 3, 5, 7].pack("C4"))

    assert_equal [1, 3, 5, 7].map { |byte| byte / 255.0 }, texture.get_pixel(0, 0).to_a
  end

  test "checker alternates squares of the given size in both directions" do
    texture = Texture.checker(5, 4, 2, RED, GREEN)
    rows = Array.new(4) { |y| Array.new(5) { |x| texture.get_pixel(x, y).r == 1.0 ? "r" : "g" }.join }

    assert_equal %w[rrggr rrggr ggrrg ggrrg], rows
  end

  test "from_ppm checks the header and the length of the pixels" do
    Dir.mktmpdir do |dir|
      read = lambda do |content|
        File.binwrite("#{dir}/image.ppm", content)
        Texture.from_ppm("#{dir}/image.ppm")
      end

      { "GIF89a" => /Invalid PPM header/, "P3 1 1 0 0 0 0" => /max value: 0/, "P3 1 1 65536 0 0 0" => /max value: 65536/,
        "P3 1 1 255 1 2" => /truncated/, "P6 1 1 255 ab" => /truncated/, "P6 1 1 255 " => /truncated/ }.each do |content, message|
        assert_raise_message(message, content) { read.call(content) }
      end
      assert_equal [1.0, 0.0, 1.0, 1.0], read.call("P3 1 1 1 1 0 1").get_pixel(0, 0).to_a
      assert_equal [1.0, 0.0, 1.0, 1.0], read.call("P3 1 1 65535 65535 0 65535").get_pixel(0, 0).to_a
      wide = read.call("P3 1 2 4 0 0 0 1 2 3")
      assert_equal [[1, 2], [0.25, 0.5, 0.75, 1.0]], [[wide.width, wide.height], wide.get_pixel(0, 1).to_a]
    end
  end

  test "refract bends a slanted ray by the law of Snell" do
    side = Math.sqrt(0.5)
    ray = refract(Larb::Vec3.new(side, -side, 0), Larb::Vec3.new(0, 1, 0), 0.5)

    assert_in_delta side * 0.5, ray.x
    assert_in_delta(-Math.sqrt(1 - 0.125), ray.y)
    assert_in_delta 1.0, ray.length
  end

  test "smoothstep starts at its first edge" do
    assert_equal [0.0, 0.0, 0.5, 1.0, 1.0], [1.5, 2.0, 3.0, 4.0, 4.5].map { |x| smoothstep(2.0, 4.0, x) }
    assert_in_delta 0.15625, smoothstep(2.0, 4.0, 2.5)
  end
end
