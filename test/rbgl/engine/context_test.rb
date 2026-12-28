# frozen_string_literal: true

require_relative "../../test_helper"

class InspectTest < Test::Unit::TestCase
  test "describes large objects without their contents" do
    indices = RBGL::Engine::IndexBuffer.new([0, 1, 2])
    vertices = RBGL::Engine::VertexBuffer.from_array(RBGL::Engine::VertexLayout.position_color, [{ position: [0, 0, 0], color: [1, 1, 1, 1] }])

    assert_equal "#<RBGL::Engine::Context 640x480>", RBGL::Engine::Context.new(width: 640, height: 480).inspect
    assert_equal "#<RBGL::Engine::Framebuffer 640x480>", RBGL::Engine::Framebuffer.new(640, 480).inspect
    assert_equal "#<RBGL::Engine::Texture 4x2>", RBGL::Engine::Texture.new(4, 2).inspect
    assert_equal "#<RBGL::Engine::VertexBuffer vertices=1 attributes=position,color>", vertices.inspect
    assert_equal "#<RBGL::Engine::IndexBuffer indices=3>", indices.inspect
  end
end

class ContextTest < Test::Unit::TestCase
  setup do
    @ctx = RBGL::Engine::Context.new(width: 100, height: 100)
    @pipeline = RBGL::Engine::Pipeline.create do
      vertex do |input, _uniforms, output|
        output.position = input[:position]
        output.color = input[:color]
      end
      fragment do |input, _uniforms, output|
        output.color = input[:color] || Larb::Color.new(1, 1, 1, 1)
      end
    end
    @layout = RBGL::Engine::VertexLayout.position_color
    @vb = RBGL::Engine::VertexBuffer.new(@layout)
    @ib = RBGL::Engine::IndexBuffer.new
  end

  test "initializes with framebuffer and rasterizer" do
    assert_kind_of RBGL::Engine::Framebuffer, @ctx.framebuffer
    assert_kind_of RBGL::Engine::Rasterizer, @ctx.rasterizer
  end

  test "a viewport holds the picture of a context of its size" do
    random = Random.new(1)
    vertices = Array.new(24) { { position: Larb::Vec4.new(random.rand(-2.0..2.0), random.rand(-2.0..2.0), random.rand(-1.0..1.0), random.rand(0.5..1.5)), color: Array.new(4) { random.rand } } }
    layout = RBGL::Engine::VertexLayout.new do
      attribute :position, 4
      attribute :color, 4
    end
    buffer = RBGL::Engine::VertexBuffer.from_array(layout, vertices)
    @pipeline.cull_mode = :none
    @pipeline.point_size = 9
    draw = lambda do |context|
      context.clear(color: Larb::Color.new(0, 0, 1, 1))
      context.bind_pipeline(@pipeline)
      context.bind_vertex_buffer(buffer)
      %i[triangles lines points].each { |mode| context.draw_arrays(mode, 0, 24) }
      context.aspect_ratio
    end
    small = RBGL::Engine::Context.new(width: 30, height: 40)
    draw.call(small)
    outside = @ctx.framebuffer.get_pixel(0, 0)

    [[20, 10], [-12, 85]].each do |left, top|
      @ctx.clear
      assert_equal 0.75, @ctx.viewport(left, top, 30, 40) { draw.call(@ctx) }
      100.times do |y|
        100.times do |x|
          inside = x.between?(left, left + 29) && y.between?(top, top + 39)
          expected = inside ? small.framebuffer.get_pixel(x - left, y - top) : outside
          assert_equal expected, @ctx.framebuffer.get_pixel(x, y) if expected != @ctx.framebuffer.get_pixel(x, y)
          assert_equal Float::INFINITY, @ctx.framebuffer.get_depth(x, y) if !inside && @ctx.framebuffer.get_depth(x, y).finite?
        end
      end
    end
  end

  test "a viewport ends with its block" do
    assert_raise(RuntimeError) { @ctx.viewport(0, 0, 20, 10) { raise "stop" } }
    assert_equal 1.0, @ctx.aspect_ratio
    @ctx.viewport(0, 0, 50, 100) do
      @ctx.viewport(0, 0, 20, 10) { assert_equal 2.0, @ctx.aspect_ratio }
      assert_equal 0.5, @ctx.aspect_ratio
    end
    assert_equal({ x: 0, y: 0, width: 100, height: 100 }, @ctx.rasterizer.viewport)
    [[0, 0, 0, 1], [0, 0, 1, -1], [0.5, 0, 1, 1]].each do |area|
      assert_raise(ArgumentError) { @ctx.viewport(*area) { flunk } }
    end
    assert_equal 1.0, @ctx.aspect_ratio
  end

  test "drawing names a missing pipeline stage" do
    @ctx.bind_vertex_buffer(@vb)
    { vertex: "fragment", fragment: "vertex" }.each do |given, missing|
      @ctx.bind_pipeline(RBGL::Engine::Pipeline.create { public_send(given) { |_input, _uniforms, _output| nil } })

      error = assert_raise(RuntimeError) { @ctx.draw_arrays(:triangles, 0, 0) }
      assert_equal "The pipeline has no #{missing} stage", error.message
    end
  end

  test "width returns framebuffer width" do
    assert_equal 100, @ctx.width
  end

  test "height returns framebuffer height" do
    assert_equal 100, @ctx.height
  end

  test "aspect_ratio returns correct ratio" do
    assert_equal 1.0, @ctx.aspect_ratio
  end

  test "bind_pipeline stores pipeline" do
    @ctx.bind_pipeline(@pipeline)
  end

  test "bind_vertex_buffer stores buffer" do
    @ctx.bind_vertex_buffer(@vb)
  end

  test "bind_index_buffer stores buffer" do
    @ctx.bind_index_buffer(@ib)
  end

  test "set_uniform sets single uniform" do
    @ctx.set_uniform(:time, 1.0)
  end

  test "set_uniforms sets multiple uniforms" do
    @ctx.set_uniforms(time: 1.0, mouse: [0, 0])
  end

  test "clear resets framebuffer" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @ctx.framebuffer.set_pixel(50, 50, red)
    @ctx.clear
    assert_equal 0.0, @ctx.framebuffer.get_pixel(50, 50).r
  end

  test "resize updates framebuffer dimensions" do
    @ctx.resize(width: 64, height: 48)

    assert_equal 64, @ctx.width
    assert_equal 48, @ctx.height
  end

  test "draw_arrays raises without pipeline" do
    @ctx.bind_vertex_buffer(@vb)
    assert_raise(RuntimeError) do
      @ctx.draw_arrays(:triangles, 0, 3)
    end
  end

  test "draw_arrays raises without vertex buffer" do
    @ctx.bind_pipeline(@pipeline)
    assert_raise(RuntimeError) do
      @ctx.draw_arrays(:triangles, 0, 3)
    end
  end

  test "draw_arrays with triangles mode" do
    setup_triangle
    @ctx.draw_arrays(:triangles, 0, 3)
  end

  test "draw_arrays with lines mode" do
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, 0, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, 0, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @ctx.bind_vertex_buffer(@vb)
    @ctx.draw_arrays(:lines, 0, 2)
  end

  test "draw_arrays with points mode" do
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(0, 0, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @ctx.bind_vertex_buffer(@vb)
    @ctx.draw_arrays(:points, 0, 1)
  end

  test "draw_arrays supports Vec2 clip positions" do
    layout = RBGL::Engine::VertexLayout.new do
      attribute :position, 2
      attribute :color, 4
    end
    vertices = RBGL::Engine::VertexBuffer.new(layout)
    vertices.add_vertex(position: Larb::Vec2.new(0, 0), color: Larb::Color.white)
    @ctx.bind_pipeline(@pipeline)
    @ctx.bind_vertex_buffer(vertices)

    @ctx.draw_arrays(:points, 0, 1)

    assert_equal Larb::Color.white.to_a, @ctx.framebuffer.get_pixel(50, 50).to_a
  end

  test "draw_arrays with triangle_strip mode" do
    setup_quad_strip
    @ctx.draw_arrays(:triangle_strip, 0, 4)
  end

  test "draw_arrays with triangle_fan mode" do
    setup_quad_strip
    @ctx.draw_arrays(:triangle_fan, 0, 4)
  end

  test "draw_elements raises without index buffer" do
    @ctx.bind_pipeline(@pipeline)
    @ctx.bind_vertex_buffer(@vb)
    assert_raise(RuntimeError) do
      @ctx.draw_elements(:triangles, 3)
    end
  end

  test "draw_elements with triangles mode" do
    setup_indexed_triangle
    @ctx.draw_elements(:triangles, 3)
  end

  test "draw calls reject invalid ranges" do
    setup_indexed_triangle

    assert_raise(ArgumentError) { @ctx.draw_arrays(:triangles, -1, 3) }
    assert_raise(ArgumentError) { @ctx.draw_arrays(:triangles, 0, 4) }
    assert_raise(ArgumentError) { @ctx.draw_elements(:triangles, 3, -1) }
    assert_raise(ArgumentError) { @ctx.draw_elements(:triangles, 4) }
  end

  test "draw_elements rejects indices outside the vertex buffer" do
    setup_triangle
    @ctx.bind_index_buffer(RBGL::Engine::IndexBuffer.new([0, 1, 3]))

    assert_raise(ArgumentError) { @ctx.draw_elements(:triangles, 3) }
  end

  test "draw_elements with lines mode" do
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, 0, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, 0, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @ib.add(0, 1)
    @ctx.bind_vertex_buffer(@vb)
    @ctx.bind_index_buffer(@ib)
    @ctx.draw_elements(:lines, 2)
  end

  test "draw_elements with triangle_strip mode" do
    setup_indexed_quad_strip
    @ctx.draw_elements(:triangle_strip, 4)
  end

  test "draw_elements with triangle_fan mode" do
    setup_indexed_quad_strip
    @ctx.draw_elements(:triangle_fan, 4)
  end

  test "draw_arrays raises for unsupported primitive mode" do
    setup_triangle

    assert_raise(ArgumentError) do
      @ctx.draw_arrays(:quads, 0, 4)
    end
  end

  test "draw_elements raises for unsupported primitive mode" do
    setup_indexed_triangle

    assert_raise(ArgumentError) do
      @ctx.draw_elements(:quads, 3)
    end
  end

  test "draw_elements caches processed vertices for repeated indices" do
    vertex_calls = 0
    pipeline = RBGL::Engine::Pipeline.create do
      self.cull_mode = :none

      vertex do |input, _uniforms, output|
        vertex_calls += 1
        output.position = input[:position]
        output.color = input[:color]
      end

      fragment do |input, _uniforms, output|
        output.color = input[:color]
      end
    end

    @vb.add_vertex(position: Larb::Vec4.new(0, 0.5, 0, 1), color: Larb::Color.new(1, 0, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, -0.5, 0, 1), color: Larb::Color.new(0, 1, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, -0.5, 0, 1), color: Larb::Color.new(0, 0, 1, 1))
    @ib.add(0, 1, 2, 0, 2, 1)
    @ctx.bind_pipeline(pipeline)
    @ctx.bind_vertex_buffer(@vb)
    @ctx.bind_index_buffer(@ib)

    @ctx.draw_elements(:triangles, 6)

    assert_equal 3, vertex_calls
  end

  test "clip_triangle? perspective divides Vec4 positions" do
    v0 = RBGL::Engine::ShaderIO.new
    v1 = RBGL::Engine::ShaderIO.new
    v2 = RBGL::Engine::ShaderIO.new

    v0[:position] = Larb::Vec4.new(4.0, 0.0, 0.0, 2.0)
    v1[:position] = Larb::Vec4.new(6.0, 0.0, 0.0, 2.0)
    v2[:position] = Larb::Vec4.new(8.0, 0.0, 0.0, 2.0)

    assert_true @ctx.send(:clip_triangle?, v0, v1, v2)
  end

  test "clip_triangle keeps partially visible triangles and returns clipped vertices" do
    v0 = shader_vertex(Larb::Vec4.new(-0.5, 0.0, 0.0, 1.0))
    v1 = shader_vertex(Larb::Vec4.new(1.5, 0.0, 0.0, 1.0))
    v2 = shader_vertex(Larb::Vec4.new(0.0, 0.5, 0.0, 1.0))

    clipped = @ctx.send(:clip_triangle, v0, v1, v2)

    assert_equal 2, clipped.size
    assert_false @ctx.send(:clip_triangle?, v0, v1, v2)
    assert(clipped.all? { |triangle| triangle.size == 3 })
    assert(clipped.all? { |triangle|
      triangle.all? do |vertex|
        position = vertex[:position]
        position && position.x.abs <= position.w + 1e-6 &&
          position.y.abs <= position.w + 1e-6 &&
          position.z.abs <= position.w + 1e-6
      end
    })
  end

  test "clip_triangle returns fully visible vertices without copying" do
    vertices = [
      shader_vertex(Larb::Vec4.new(-0.5, 0.0, 0.0, 1.0)),
      shader_vertex(Larb::Vec4.new(0.5, 0.0, 0.0, 1.0)),
      shader_vertex(Larb::Vec4.new(0.0, 0.5, 0.0, 1.0))
    ]

    clipped = @ctx.send(:clip_triangle, *vertices)

    assert_equal 1, clipped.size
    vertices.each_with_index { |vertex, index| assert_same vertex, clipped.first[index] }
  end

  test "clip_line keeps partially visible lines and returns clipped segment" do
    v0 = shader_vertex(Larb::Vec4.new(-1.5, 0.0, 0.0, 1.0))
    v1 = shader_vertex(Larb::Vec4.new(0.5, 0.0, 0.0, 1.0))

    clipped = @ctx.send(:clip_line, v0, v1)

    assert_not_nil clipped
    assert_equal 2, clipped.size
    assert(clipped.all? do |vertex|
      position = vertex[:position]
      position.x.abs <= position.w + 1e-6 &&
        position.y.abs <= position.w + 1e-6 &&
        position.z.abs <= position.w + 1e-6
    end)
  end

  test "point_visible? rejects points outside the frustum" do
    inside = shader_vertex(Larb::Vec4.new(0.0, 0.0, 0.0, 1.0))
    outside = shader_vertex(Larb::Vec4.new(2.0, 0.0, 0.0, 1.0))

    assert_true @ctx.send(:point_visible?, inside)
    assert_false @ctx.send(:point_visible?, outside)
  end

  test "draw_arrays clips triangles crossing the view frustum" do
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, 0.0, 0.0, 1.0), color: Larb::Color.new(1, 0, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(1.5, 0.0, 0.0, 1.0), color: Larb::Color.new(0, 1, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.0, 0.75, 0.0, 1.0), color: Larb::Color.new(0, 0, 1, 1))
    @ctx.bind_vertex_buffer(@vb)

    @ctx.draw_arrays(:triangles, 0, 3)

    color = @ctx.framebuffer.get_pixel(60, 35)
    assert (color.r + color.g + color.b).positive?
  end

  test "draw_arrays clips lines crossing the view frustum" do
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(-1.5, 0.0, 0.0, 1.0), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, 0.0, 0.0, 1.0), color: Larb::Color.new(1, 1, 1, 1))
    @ctx.bind_vertex_buffer(@vb)

    @ctx.draw_arrays(:lines, 0, 2)

    color = @ctx.framebuffer.get_pixel(40, 50)
    assert (color.r + color.g + color.b).positive?
  end

  test "draw_arrays rejects points outside the view frustum" do
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(2.0, 0.0, 0.0, 1.0), color: Larb::Color.new(1, 1, 1, 1))
    @ctx.bind_vertex_buffer(@vb)

    @ctx.draw_arrays(:points, 0, 1)

    assert_equal 0, colored_pixel_count
  end

  test "draw_arrays respects pipeline depth_test setting" do
    render_triangle(color: Larb::Color.new(1, 0, 0, 1), z: 0.0)
    render_triangle(color: Larb::Color.new(0, 0, 1, 1), z: 0.5, depth_test: false)

    color = @ctx.framebuffer.get_pixel(50, 50)
    assert_in_delta 0.0, color.r, 0.001
    assert_in_delta 1.0, color.b, 0.001
  end

  test "draw_arrays respects pipeline depth_write setting" do
    render_triangle(color: Larb::Color.new(1, 0, 0, 1), z: 0.0, depth_write: false)
    render_triangle(color: Larb::Color.new(0, 0, 1, 1), z: 0.5)

    color = @ctx.framebuffer.get_pixel(50, 50)
    assert_in_delta 0.0, color.r, 0.001
    assert_in_delta 1.0, color.b, 0.001
    assert_in_delta 0.75, @ctx.framebuffer.get_depth(50, 50), 0.001
  end

  test "draw_arrays respects pipeline blend mode" do
    render_triangle(color: Larb::Color.new(1, 0, 0, 1), z: 0.0)
    render_triangle(color: Larb::Color.new(0, 0, 1, 0.5), z: -0.1, blend_mode: :alpha)

    color = @ctx.framebuffer.get_pixel(50, 50)
    assert_in_delta 0.5, color.r, 1.0 / 255
    assert_in_delta 0.0, color.g, 0.001
    assert_in_delta 0.5, color.b, 1.0 / 255
  end

  test "clipped primitives interpolate array attributes" do
    layout = RBGL::Engine::VertexLayout.new do
      attribute :position, 4
      attribute :weights, 5
    end
    vertices = [[-1.0, -0.5], [3.0, -0.5], [-1.0, 0.5]].map do |x, y|
      { position: Larb::Vec4.new(x, y, 0.0, 1.0), weights: [(x + 1.0) / 4.0, 0, 0, 0, 0] }
    end
    pipeline = RBGL::Engine::Pipeline.create do
      vertex do |input, _uniforms, output|
        output.position = input.position
        output.weights = input.weights
      end
      fragment { |input, _uniforms, output| output.color = Larb::Color.new(input.weights[0], 0.0, 0.0, 1.0) }
    end
    pipeline.cull_mode = :none
    @ctx.bind_pipeline(pipeline)
    @ctx.bind_vertex_buffer(RBGL::Engine::VertexBuffer.from_array(layout, vertices))

    { triangles: [70, 3], lines: [75, 2] }.each do |mode, (row, count)|
      @ctx.clear
      @ctx.draw_arrays(mode, 0, count)

      [10, 50, 90].each do |x|
        assert_in_delta x / 200.0, @ctx.framebuffer.get_pixel(x, row).r, 0.01, mode.to_s
      end
    end
  end

  test "discarded fragments leave color and depth untouched" do
    pipeline = RBGL::Engine::Pipeline.create do
      vertex { |input, _uniforms, output| output.position = input.position }
      fragment do |_input, uniforms, output|
        output.color = Larb::Color.red
        begin
          discard if uniforms.hidden
        rescue StandardError
          flunk "discard must not be rescuable"
        end
      end
    end
    pipeline.cull_mode = :none
    @ctx.bind_pipeline(pipeline)
    @ctx.bind_vertex_buffer(
      RBGL::Engine::VertexBuffer.from_array(
        RBGL::Engine::VertexLayout.position_only,
        [[-0.5, -0.5], [0.5, -0.5], [0.0, 0.5]].map { |x, y| { position: Larb::Vec3.new(x, y, 0.0) } }
      )
    )

    { triangles: 3, lines: 2, points: 1 }.each do |mode, count|
      @ctx.clear
      @ctx.set_uniform(:hidden, true)
      @ctx.draw_arrays(mode, 0, count)
      assert_equal 0, colored_pixel_count, mode.to_s
      assert_true @ctx.framebuffer.depth_buffer.all?(Float::INFINITY), mode.to_s

      @ctx.set_uniform(:hidden, false)
      @ctx.draw_arrays(mode, 0, count)
      assert_operator colored_pixel_count, :>, 0, mode.to_s
    end
  end

  test "wireframe draws the edges of the triangles that face the camera" do
    setup_triangle
    @pipeline.wireframe = true
    @ctx.draw_arrays(:triangles, 0, 3)

    edges = colored_pixel_count
    assert_operator edges, :>, 100
    assert_operator edges, :<, 200
    assert_equal 0, @ctx.framebuffer.get_pixel(50, 60).r
    assert_operator @ctx.framebuffer.get_pixel(50, 26).r, :>, 0.9
    { back: 0, front: edges, none: edges }.each do |mode, count|
      @ctx.clear
      @pipeline.cull_mode = mode
      @ib = RBGL::Engine::IndexBuffer.new([0, 2, 1])
      @ctx.bind_index_buffer(@ib)
      @ctx.draw_elements(:triangles, 3)
      assert_equal count, colored_pixel_count, mode.to_s
    end
  end

  test "wireframe draws no edge where the image cuts a triangle" do
    @pipeline.wireframe = true
    @ctx.bind_pipeline(@pipeline)
    # The first corner is behind the camera.
    [[0, 9, 0, -1], [-0.5, -0.5, 0, 1], [0.5, -0.5, 0, 1]].each { |position| @vb.add_vertex(position: Larb::Vec4.new(*position), color: Larb::Color.white) }
    @ctx.bind_vertex_buffer(@vb)
    [:front, :back].each do |mode|
      @ctx.clear
      @pipeline.cull_mode = mode
      @ctx.draw_arrays(:triangles, 0, 3)
      solid = drawn_as_solid
      assert_equal solid, colored_pixel_count.positive?, mode.to_s
    end
    assert_raise(ArgumentError) { @pipeline.wireframe = 1 }
  end

  test "depth_bias draws the edges of a triangle in front of its surface" do
    setup_triangle
    @ctx.draw_arrays(:triangles, 0, 3)
    @pipeline.wireframe = true
    @pipeline.fragment { |_, _, output| output.color = Larb::Color.new(1, 1, 1, 0.5) }
    edges = [0.01, -0.01].map do |bias|
      @pipeline.depth_bias = bias
      @ctx.draw_arrays(:triangles, 0, 3)
      @ctx.framebuffer.to_rgba_bytes.unpack("L<*").count { |pixel| pixel >> 24 == 128 }
    end

    # The surface does not cover all points of its outline.
    assert_operator edges[0], :<, 110
    assert_operator edges[1], :>, 140
  end

  test "shades only the points of a line that are in front" do
    @ctx.clear(depth: 0.4)
    shaded = 0
    @pipeline.fragment { |_, _, output| shaded += 1; output.color = Larb::Color.white }
    setup_triangle
    @ctx.draw_arrays(:lines, 0, 2)
    assert_equal 0, shaded

    @pipeline.depth_test = false
    @ctx.draw_arrays(:lines, 0, 2)
    assert_operator shaded, :>, 40
  end

  test "point_size sets the footprint of drawn points" do
    @pipeline.point_size = 4
    @ctx.bind_pipeline(@pipeline)
    @ctx.bind_vertex_buffer(
      RBGL::Engine::VertexBuffer.from_array(
        RBGL::Engine::VertexLayout.position_color, [{ position: Larb::Vec3.new(0, 0, 0), color: Larb::Color.white }]
      )
    )

    @ctx.draw_arrays(:points, 0, 1)

    assert_equal 16, colored_pixel_count
  end

  private

  # Whether the triangle appears without wireframe.
  def drawn_as_solid
    solid = RBGL::Engine::Context.new(width: 100, height: 100)
    pipeline = @pipeline.dup
    pipeline.wireframe = false
    solid.bind_pipeline(pipeline)
    solid.bind_vertex_buffer(@vb)
    solid.draw_arrays(:triangles, 0, 3)
    solid.framebuffer.depth_buffer.any?(&:finite?)
  end

  def setup_triangle
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(0, 0.5, 0, 1), color: Larb::Color.new(1, 0, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, -0.5, 0, 1), color: Larb::Color.new(0, 1, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, -0.5, 0, 1), color: Larb::Color.new(0, 0, 1, 1))
    @ctx.bind_vertex_buffer(@vb)
  end

  def setup_quad_strip
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, 0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, -0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, 0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, -0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @ctx.bind_vertex_buffer(@vb)
  end

  def setup_indexed_triangle
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(0, 0.5, 0, 1), color: Larb::Color.new(1, 0, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, -0.5, 0, 1), color: Larb::Color.new(0, 1, 0, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, -0.5, 0, 1), color: Larb::Color.new(0, 0, 1, 1))
    @ib.add(0, 1, 2)
    @ctx.bind_vertex_buffer(@vb)
    @ctx.bind_index_buffer(@ib)
  end

  def setup_indexed_quad_strip
    @ctx.bind_pipeline(@pipeline)
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, 0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(-0.5, -0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, 0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @vb.add_vertex(position: Larb::Vec4.new(0.5, -0.5, 0, 1), color: Larb::Color.new(1, 1, 1, 1))
    @ib.add(0, 1, 2, 3)
    @ctx.bind_vertex_buffer(@vb)
    @ctx.bind_index_buffer(@ib)
  end

  def render_triangle(color:, z:, depth_test: true, depth_write: true, blend_mode: :none)
    pipeline = RBGL::Engine::Pipeline.create do
      self.cull_mode = :none
      self.depth_test = depth_test
      self.depth_write = depth_write
      self.blend_mode = blend_mode

      vertex do |input, _uniforms, output|
        output.position = input[:position]
        output.color = input[:color]
      end

      fragment do |input, _uniforms, output|
        output.color = input[:color]
      end
    end

    vb = RBGL::Engine::VertexBuffer.new(@layout)
    vb.add_vertex(position: Larb::Vec3.new(0, 0.5, z), color: color)
    vb.add_vertex(position: Larb::Vec3.new(-0.5, -0.5, z), color: color)
    vb.add_vertex(position: Larb::Vec3.new(0.5, -0.5, z), color: color)

    @ctx.bind_pipeline(pipeline)
    @ctx.bind_vertex_buffer(vb)
    @ctx.draw_arrays(:triangles, 0, 3)
  end

  def shader_vertex(position, color = Larb::Color.new(1, 1, 1, 1))
    vertex = RBGL::Engine::ShaderIO.new
    vertex[:position] = position
    vertex[:color] = color
    vertex
  end

  def colored_pixel_count
    @ctx.height.times.sum do |y|
      @ctx.width.times.count do |x|
        color = @ctx.framebuffer.get_pixel(x, y)
        (color.r + color.g + color.b).positive?
      end
    end
  end
end
