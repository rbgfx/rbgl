# frozen_string_literal: true

require_relative "../../test_helper"

class RasterizerTest < Test::Unit::TestCase
  setup do
    @fb = RBGL::Engine::Framebuffer.new(100, 100)
    @rasterizer = RBGL::Engine::Rasterizer.new(@fb)
    @interpolator = RBGL::Engine::Rasterizer::AttributeInterpolator.new
    @fragment_shader = RBGL::Engine::FragmentShader.new do |_input, _uniforms, output|
      output.color = Larb::Color.new(1, 0, 0, 1)
    end
    @uniforms = RBGL::Engine::Uniforms.new
  end

  test "initializes with framebuffer and viewport" do
    assert_equal({ x: 0, y: 0, width: 100, height: 100 }, @rasterizer.viewport)
  end

  test "viewport can be changed" do
    @rasterizer.viewport = { x: 10, y: 10, width: 80, height: 80 }
    assert_equal 10, @rasterizer.viewport[:x]
  end

  test "rasterize_triangle draws triangle" do
    v0 = create_vertex(0.0, 0.5, 0.0)
    v1 = create_vertex(-0.5, -0.5, 0.0)
    v2 = create_vertex(0.5, -0.5, 0.0)

    @rasterizer.rasterize_triangle(v0, v1, v2, @fragment_shader, @uniforms)

    center_color = @fb.get_pixel(50, 50)
    assert_equal 1.0, center_color.r
  end

  test "rasterize_triangle respects back face culling" do
    v0 = create_vertex(0.0, 0.5, 0.0)
    v1 = create_vertex(0.5, -0.5, 0.0)
    v2 = create_vertex(-0.5, -0.5, 0.0)

    @rasterizer.rasterize_triangle(v0, v1, v2, @fragment_shader, @uniforms, cull_mode: :back)

    center_color = @fb.get_pixel(50, 50)
    assert_equal 0.0, center_color.r
  end

  test "rasterize_triangle respects front face culling" do
    v0 = create_vertex(0.0, 0.5, 0.0)
    v1 = create_vertex(-0.5, -0.5, 0.0)
    v2 = create_vertex(0.5, -0.5, 0.0)

    @rasterizer.rasterize_triangle(v0, v1, v2, @fragment_shader, @uniforms, cull_mode: :front)

    center_color = @fb.get_pixel(50, 50)
    assert_equal 0.0, center_color.r
  end

  test "rasterize_triangle with no culling" do
    v0 = create_vertex(0.0, 0.5, 0.0)
    v1 = create_vertex(0.5, -0.5, 0.0)
    v2 = create_vertex(-0.5, -0.5, 0.0)

    @rasterizer.rasterize_triangle(v0, v1, v2, @fragment_shader, @uniforms, cull_mode: :none)

    center_color = @fb.get_pixel(50, 50)
    assert_equal 1.0, center_color.r
  end

  test "rasterize_triangle skips degenerate triangles" do
    v0 = create_vertex(0.0, 0.0, 0.0)
    v1 = create_vertex(0.0, 0.0, 0.0)
    v2 = create_vertex(0.0, 0.0, 0.0)

    @rasterizer.rasterize_triangle(v0, v1, v2, @fragment_shader, @uniforms)
  end

  test "rasterize_line draws line" do
    v0 = create_vertex(-0.5, 0.0, 0.0)
    v1 = create_vertex(0.5, 0.0, 0.0)

    @rasterizer.rasterize_line(v0, v1, @fragment_shader, @uniforms)

    middle_color = @fb.get_pixel(50, 50)
    assert_equal 1.0, middle_color.r
  end

  test "rasterize_line interpolates depth in screen space" do
    v0 = create_vertex(-0.5, 0.0, -1.0, 1.0)
    v1 = create_vertex(1.0, 0.0, 2.0, 2.0)

    @rasterizer.rasterize_line(v0, v1, @fragment_shader, @uniforms)

    assert_in_delta 0.5, @fb.get_depth(50, 50), 1e-10
  end

  test "rasterize_line interpolation is independent of endpoint order" do
    framebuffer = RBGL::Engine::Framebuffer.new(5, 2)
    rasterizer = RBGL::Engine::Rasterizer.new(framebuffer)
    rasterizer.viewport = { x: 0, y: 0, width: 4, height: 2 }
    v0 = create_vertex(-1.0, 1.0, -1.0)
    v0[:weight] = 0.0
    v1 = create_vertex(1.0, 0.0, 1.0)
    v1[:weight] = 1.0
    shader = RBGL::Engine::FragmentShader.new do |input, _uniforms, output|
      output.color = Larb::Color.new(input[:weight], 0, 0, 1)
    end

    rasterizer.rasterize_line(v0, v1, shader, @uniforms)
    forward = [framebuffer.get_pixel(1, 0).r, framebuffer.get_depth(1, 0)]
    framebuffer.clear
    rasterizer.rasterize_line(v1, v0, shader, @uniforms)
    reverse = [framebuffer.get_pixel(1, 0).r, framebuffer.get_depth(1, 0)]

    assert_equal forward, reverse
  end

  test "line endpoints cover the same pixels as points" do
    framebuffer = RBGL::Engine::Framebuffer.new(8, 8)
    rasterizer = RBGL::Engine::Rasterizer.new(framebuffer)
    bottom_row = 1 - (2 * 7.75 / 8)
    endpoints = [create_vertex(-0.55, bottom_row, 0.0), create_vertex(0.95, bottom_row, 0.0)]

    endpoints.each { |vertex| rasterizer.rasterize_point(vertex, @fragment_shader, @uniforms) }
    points = framebuffer.each_packed_pixel.to_a
    framebuffer.clear
    rasterizer.rasterize_line(*endpoints, @fragment_shader, @uniforms)
    line = framebuffer.each_packed_pixel.to_a

    red = points.max
    assert_equal [57, 63], points.each_index.select { |index| points[index] == red }
    assert_equal (57..63).to_a, line.each_index.select { |index| line[index] == red }
  end

  test "rasterize_triangle interpolates depth in screen space" do
    framebuffer = RBGL::Engine::Framebuffer.new(4, 4)
    rasterizer = RBGL::Engine::Rasterizer.new(framebuffer)
    vertices = [
      create_vertex(-1.0, 1.0, -1.0, 1.0),
      create_vertex(2.0, 2.0, 2.0, 2.0),
      create_vertex(-2.0, -2.0, 2.0, 2.0)
    ]

    rasterizer.rasterize_triangle(*vertices, @fragment_shader, @uniforms, cull_mode: :none)

    assert_in_delta 0.25, framebuffer.get_depth(0, 0), 1e-10
  end

  test "shared triangle edge is rasterized once" do
    framebuffer = RBGL::Engine::Framebuffer.new(4, 4)
    rasterizer = RBGL::Engine::Rasterizer.new(framebuffer)
    corners = [
      create_vertex(-1.0, 1.0, 0.0),
      create_vertex(1.0, 1.0, 0.0),
      create_vertex(1.0, -1.0, 0.0),
      create_vertex(-1.0, -1.0, 0.0)
    ]
    shader = RBGL::Engine::FragmentShader.new do |_input, _uniforms, output|
      output.color = Larb::Color.new(1.0, 0.0, 0.0, 0.5)
    end

    [[0, 1, 2], [0, 2, 3]].each do |indices|
      rasterizer.rasterize_triangle(
        *indices.map { |index| corners[index] }, shader, @uniforms,
        cull_mode: :none, depth_test: false, depth_write: false, blend_mode: :alpha
      )
    end

    assert_equal framebuffer.get_pixel(1, 0).r, framebuffer.get_pixel(1, 1).r
  end

  test "triangles around a point leave no gap" do
    framebuffer = RBGL::Engine::Framebuffer.new(10, 10)
    rasterizer = RBGL::Engine::Rasterizer.new(framebuffer)
    center = create_vertex(-0.8, -0.4, 0.0)
    corners = [[-1.0, 1.0], [1.0, 1.0], [1.0, -1.0], [-1.0, -1.0]].map { |x, y| create_vertex(x, y, 0.0) }
    shaded = 0
    counting_shader = RBGL::Engine::FragmentShader.new { |_input, _uniforms, _output| shaded += 1 }

    4.times do |side|
      rasterizer.rasterize_triangle(
        center, corners[side], corners[(side + 1) % 4], counting_shader, @uniforms, depth_test: false
      )
    end

    assert_equal 100, shaded
    assert_equal 100, framebuffer.color_buffer.count { |color| color.r == 1.0 }
  end

  test "hidden triangle fragments are not shaded" do
    near = [create_vertex(0.0, 0.5, -0.5), create_vertex(-0.5, -0.5, -0.5), create_vertex(0.5, -0.5, -0.5)]
    far = [create_vertex(0.0, 0.5, 0.5), create_vertex(-0.5, -0.5, 0.5), create_vertex(0.5, -0.5, 0.5)]
    shaded = 0
    counting_shader = RBGL::Engine::FragmentShader.new { |_input, _uniforms, _output| shaded += 1 }

    @rasterizer.rasterize_triangle(*near, @fragment_shader, @uniforms)
    before = @fb.to_rgba_bytes
    @rasterizer.rasterize_triangle(*far, counting_shader, @uniforms)

    assert_equal 0, shaded
    assert_equal before, @fb.to_rgba_bytes

    @rasterizer.rasterize_triangle(*far, counting_shader, @uniforms, depth_test: false)
    assert_equal colored_pixel_count, shaded
  end

  test "rasterize_point draws point" do
    v = create_vertex(0.0, 0.0, 0.0)

    @rasterizer.rasterize_point(v, @fragment_shader, @uniforms)

    center_color = @fb.get_pixel(50, 50)
    assert_equal 1.0, center_color.r
  end

  test "rasterize_point draws the center of a one-pixel framebuffer" do
    framebuffer = RBGL::Engine::Framebuffer.new(1, 1)
    rasterizer = RBGL::Engine::Rasterizer.new(framebuffer)

    rasterizer.rasterize_point(create_vertex(0.0, 0.0, 0.0), @fragment_shader, @uniforms)

    assert_equal Larb::Color.red.to_a, framebuffer.get_pixel(0, 0).to_a
  end

  test "rasterize_point with size draws larger point" do
    v = create_vertex(0.0, 0.0, 0.0)

    @rasterizer.rasterize_point(v, @fragment_shader, @uniforms, size: 5)

    assert_equal 25, colored_pixel_count
  end

  test "rasterize_point with even size uses exact pixel footprint" do
    v = create_vertex(0.0, 0.0, 0.0)

    @rasterizer.rasterize_point(v, @fragment_shader, @uniforms, size: 2)

    assert_equal 4, colored_pixel_count
  end

  test "rasterize_point delegates to point renderer" do
    v = create_vertex(0.0, 0.0, 0.0)
    calls = []
    point_renderer = Object.new
    point_renderer.define_singleton_method(:rasterize) do |vertex, fragment_shader, uniforms, state|
      calls << [vertex, fragment_shader, uniforms, state]
    end
    @rasterizer.instance_variable_set(:@point_renderer, point_renderer)

    @rasterizer.rasterize_point(v, @fragment_shader, @uniforms, size: 3, depth_test: false, blend_mode: :alpha)

    assert_equal 1, calls.size
    assert_equal v, calls[0][0]
    assert_equal({ size: 3, depth_test: false, depth_write: true, blend_mode: :alpha }, calls[0][3])
  end

  test "interpolate_value handles supported attribute types" do
    vec2 = @interpolator.interpolate_values(
      [Larb::Vec2.new(0.0, 1.0), Larb::Vec2.new(2.0, 3.0), Larb::Vec2.new(4.0, 5.0)],
      [0.25, 0.25, 0.5]
    )
    vec3 = @interpolator.interpolate_values(
      [Larb::Vec3.new(0.0, 1.0, 2.0), Larb::Vec3.new(2.0, 3.0, 4.0), Larb::Vec3.new(4.0, 5.0, 6.0)],
      [0.25, 0.25, 0.5]
    )
    vec4 = @interpolator.interpolate_values(
      [Larb::Vec4.new(0.0, 1.0, 2.0, 3.0), Larb::Vec4.new(2.0, 3.0, 4.0, 5.0),
       Larb::Vec4.new(4.0, 5.0, 6.0, 7.0)],
      [0.25, 0.25, 0.5]
    )
    numeric = @interpolator.interpolate_values([1.0, 3.0, 5.0], [0.25, 0.25, 0.5])
    numeric_array = @interpolator.interpolate_values([[0.0, 2.0], [2.0, 4.0], [4.0, 6.0]], [0.25, 0.25, 0.5])
    passthrough = Object.new
    same_object = @interpolator.interpolate_values([passthrough, Object.new, Object.new], [0.25, 0.25, 0.5])

    assert_kind_of Larb::Vec2, vec2
    assert_in_delta 2.5, vec2.x, 0.001
    assert_kind_of Larb::Vec3, vec3
    assert_in_delta 4.5, vec3.z, 0.001
    assert_kind_of Larb::Vec4, vec4
    assert_in_delta 5.5, vec4.w, 0.001
    assert_in_delta 3.5, numeric, 0.001
    assert_equal [2.5, 4.5], numeric_array
    assert_same passthrough, same_object
  end

  test "optimized interpolation handles numeric arrays and passes through other arrays" do
    vertices = Array.new(3) { RBGL::Engine::ShaderIO.new }
    vertices.each_with_index do |vertex, index|
      vertex[:samples] = [index.to_f, index + 1.0]
      vertex[:tags] = [index.to_s]
    end
    result = RBGL::Engine::ShaderIO.new

    @interpolator.interpolate_triangle(@interpolator.prepare_triangle(*vertices), 0.25, 0.25, 0.5, result: result)

    assert_equal [1.25, 2.25], result[:samples]
    assert_same vertices.first[:tags], result[:tags]

    @interpolator.interpolate_line(@interpolator.prepare(vertices.first(2)), 0.75, 0.25, result: result)
    assert_equal [0.25, 1.25], result[:samples]
  end

  test "interpolate_line_attributes handles numeric and passthrough values" do
    v0 = RBGL::Engine::ShaderIO.new
    v0[:position] = Larb::Vec4.new(-0.5, 0.0, 0.0, 1.0)
    v0[:weight] = 1.0
    v0[:tag] = :start

    v1 = RBGL::Engine::ShaderIO.new
    v1[:position] = Larb::Vec4.new(0.5, 0.0, 0.0, 1.0)
    v1[:weight] = 3.0
    v1[:tag] = :finish

    result = interpolate_line(v0, v1, 0.25)

    assert_in_delta 1.5, result[:weight], 0.001
    assert_equal :start, result[:tag]
  end

  test "interpolate_line_attributes handles vector and color values" do
    v0 = RBGL::Engine::ShaderIO.new
    v0[:position] = Larb::Vec4.new(-0.5, 0.0, 0.0, 1.0)
    v0[:uv] = Larb::Vec2.new(0.0, 1.0)
    v0[:color] = Larb::Color.new(1.0, 0.0, 0.0, 1.0)

    v1 = RBGL::Engine::ShaderIO.new
    v1[:position] = Larb::Vec4.new(0.5, 0.0, 0.0, 1.0)
    v1[:uv] = Larb::Vec2.new(1.0, 0.0)
    v1[:color] = Larb::Color.new(0.0, 0.0, 1.0, 0.5)

    result = interpolate_line(v0, v1, 0.25)

    assert_in_delta 0.25, result[:uv].x, 0.001
    assert_in_delta 0.75, result[:uv].y, 0.001
    assert_in_delta 0.75, result[:color].r, 0.001
    assert_in_delta 0.25, result[:color].b, 0.001
    assert_in_delta 0.875, result[:color].a, 0.001
  end

  test "perspective_correct_weights adjusts weights by clip w" do
    positions = [
      Larb::Vec4.new(0.0, 0.0, 0.0, 1.0),
      Larb::Vec4.new(0.0, 0.0, 0.0, 2.0),
      Larb::Vec4.new(0.0, 0.0, 0.0, 4.0)
    ]

    weights = @interpolator.perspective_correct_weights(positions, [0.25, 0.25, 0.5])

    assert_in_delta 0.5, weights[0], 0.001
    assert_in_delta 0.25, weights[1], 0.001
    assert_in_delta 0.25, weights[2], 0.001
  end

  test "interpolate_line_attributes uses perspective corrected weights" do
    v0 = RBGL::Engine::ShaderIO.new
    v0[:position] = Larb::Vec4.new(-0.5, 0.0, 0.0, 1.0)
    v0[:weight] = 0.0

    v1 = RBGL::Engine::ShaderIO.new
    v1[:position] = Larb::Vec4.new(0.5, 0.0, 0.0, 2.0)
    v1[:weight] = 1.0

    result = interpolate_line(v0, v1, 0.5)

    assert_in_delta(1.0 / 3.0, result[:weight], 0.001)
  end

  private

  def create_vertex(x, y, z, w = 1.0)
    io = RBGL::Engine::ShaderIO.new
    io[:position] = Larb::Vec4.new(x, y, z, w)
    io[:color] = Larb::Color.new(1, 1, 1, 1)
    io
  end

  def colored_pixel_count
    @fb.color_buffer.count { |color| color.r.positive? || color.g.positive? || color.b.positive? }
  end

  def interpolate_line(v0, v1, t)
    positions = [v0[:position], v1[:position]]
    weights = @interpolator.perspective_correct_weights(positions, [1.0 - t, t])
    @interpolator.interpolate([v0, v1], weights)
  end
end
