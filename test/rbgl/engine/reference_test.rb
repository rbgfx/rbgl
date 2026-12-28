# frozen_string_literal: true

require_relative "../../test_helper"

# Compares what is drawn with plain formulas for each pixel, which are slow but easy to check.
class EngineReferenceTest < Test::Unit::TestCase
  include RBGL::Engine

  WIDTH = 24
  HEIGHT = 18

  test "triangles of any position cover the pixel centers inside, with perspective" do
    random = Random.new(1)
    covered = clipped = 0
    60.times do |round|
      corners = Array.new(3) { clip_position(random, round) }
      flat = Array.new(4) { random.rand(-1.0..1.0) }
      context = context_for(bias: round.even? ? 0.0 : 0.125) { |input, output| shade(input, output, flat) }
      add_vertices(context, corners, flat)
      context.draw_arrays(:triangles, 0, 3)

      each_pixel do |x, y|
        at = [((x + 0.5) * 2 / WIDTH) - 1, 1 - ((y + 0.5) * 2 / HEIGHT)]
        weights = solve(corners.map { |corner| corner.values_at(0, 1, 3) }, [*at, 1.0]) or next
        z = weights.zip(corners).sum { |weight, corner| weight * corner[2] }
        limits = [*weights.map { |weight| weight / weights.map(&:abs).max }, 1 - z.abs]
        next if limits.any? { |limit| limit.abs < 0.02 }

        depth = context.framebuffer.get_depth(x, y)
        if limits.all?(&:positive?)
          covered += 1
          color = context.framebuffer.get_pixel(x, y)
          assert_in_delta (at[0] + 1) / 2, color.r, 0.004, "#{round}: #{x}, #{y}"
          assert_in_delta (at[1] + 1) / 2, color.g, 0.004, "#{round}: #{x}, #{y}"
          assert_in_delta ((z + 1) / 2) + (round.even? ? 0.0 : 0.125), depth, 0.004, "#{round}: #{x}, #{y}"
        else
          clipped += 1
          assert_equal Float::INFINITY, depth, "#{round}: #{x}, #{y}"
        end
      end
    end
    assert_operator covered, :>, 1000
    assert_operator clipped, :>, 1000
  end

  test "a pixel center on an edge belongs to the triangle below it, or to the left of it" do
    random = Random.new(2)
    on_edge = 0
    80.times do
      corners = Array.new(3) { [random.rand(0..11), random.rand(0..9)] }
      area = winding(corners)
      next if area.zero?

      expected = each_pixel.select do |x, y|
        corners.zip(corners.rotate).all? do |start, finish|
          side = winding([start, finish, [x, y]]) * area
          on_edge += 1 if side.zero?
          beside = start[1] == finish[1] ? [x, y + 1] : [x - 1, y]
          side.positive? || (side.zero? && (winding([start, finish, beside]) * area).positive?)
        end
      end
      context = context_for { |_input, _output| nil }
      context.bind_vertex_buffer(positions(corners.map { |x, y| at_pixel(x, y) }))
      context.draw_arrays(:triangles, 0, 3)
      assert_equal expected, drawn(context), corners.inspect
    end
    assert_operator on_edge, :>, 300
  end

  test "lines have one pixel for each step along their longer side" do
    random = Random.new(3)
    40.times do |round|
      ends = Array.new(2) { [random.rand(0.0...WIDTH), random.rand(0.0...HEIGHT), random.rand(0.0..1.0), random.rand(0.5..3.0)] }
      ends[1][round % 2] = ends[0][round % 2] if round < 4
      corners = ends.map { |x, y, z, w| at_pixel(x - 0.5, y - 0.5, (2 * z) - 1).map { |value| value * w } }
      factors = Array.new(4) { random.rand(-1.0..1.0) }
      context, back = [corners, corners.reverse].map do |both|
        context_for(bias: 0.25) { |input, output| shade(input, output, factors) }.tap do |drawing|
          add_vertices(drawing, both, factors)
          drawing.draw_arrays(:lines, 0, 2)
        end
      end
      assert_equal context.framebuffer.to_rgba_bytes, back.framebuffer.to_rgba_bytes

      first, last = ends.map { |x, y, *| [x.floor, y.floor] }
      along, across = (last[0] - first[0]).abs >= (last[1] - first[1]).abs ? [0, 1] : [1, 0]
      steps = (last[along] - first[along]).abs
      pixels = drawn(context).sort_by { |pixel| (pixel[along] - first[along]).abs }
      assert_equal((0..steps).to_a, pixels.map { |pixel| (pixel[along] - first[along]).abs })
      pixels.each_with_index do |pixel, step|
        ideal = steps.zero? ? first[across] : first[across] + ((last[across] - first[across]) * step.fdiv(steps))
        assert_in_delta ideal, pixel[across], 0.500001
        color = context.framebuffer.get_pixel(*pixel)
        assert_in_delta pixel[0] + 0.5, color.r * WIDTH, 1.2
        assert_in_delta HEIGHT - pixel[1] - 0.5, color.g * HEIGHT, 1.2
      end
      depths = [first, last].map { |pixel| context.framebuffer.get_depth(*pixel) }
      ends.zip(depths) { |(_, _, z), depth| assert_in_delta z + 0.25, depth, 1.5 / [steps, 1].max } if steps > 2
    end
  end

  test "lines and points stay within the viewport and the clip space" do
    context = context_for { |_input, _output| nil }
    context.bind_vertex_buffer(positions([[-3, 0, 0, 1], [3, 0, 0, 1], [0, -3, 0, 1], [0, 3, 0, 1], [1, 0, 0, 1], [0, -1, 0, 1], [-1, 1, 0, 1], [1.01, 0, 0, 1]]))
    context.viewport(4, 3, 10, 8) { context.draw_arrays(:lines, 0, 4) }
    assert_equal ((4...14).to_a.product([7]) | [9].product((3...11).to_a)).sort, drawn(context)

    { 1 => 0..0, 2 => -1..0, 3 => -1..1, 4 => -2..1, 7 => -3..3 }.each do |size, reach|
      context = context_for(size: size) { |_input, _output| nil }
      context.bind_vertex_buffer(positions([at_pixel(6, 7), at_pixel(0, 17), [1, -1, 0, 1], [-1, 1, 0, 1], [1.01, 0, 0, 1], [0, 0, -1.01, 1]]))
      context.draw_arrays(:points, 0, 6)
      squares = [[6, 7], [0, 17], [24, 18], [0, 0]].flat_map { |x, y| reach.map { |dx| x + dx }.product(reach.map { |dy| y + dy }) }
      assert_equal (squares & each_pixel.to_a).sort, drawn(context)
    end
  end

  test "strips, fans, indices and ranges draw the triangles they stand for" do
    random = Random.new(4)
    corners = Array.new(11) { at_pixel(random.rand(0.0..23.0), random.rand(0.0..17.0), random.rand(-1.0..1.0)) }
    order = [4, 0, 9, 2, 7, 1, 1, 8, 3, 10, 5]
    draw = lambda do |mode, options, list = nil, *range|
      context = context_for(**options) { |input, output| output.color = Larb::Color.new(input[:height].abs, 0.5, 1, 1) }
      context.bind_vertex_buffer(positions(corners))
      if list
        context.bind_index_buffer(IndexBuffer.new(list))
        context.draw_elements(mode, *(range.empty? ? [list.length] : range))
      else
        context.draw_arrays(mode, 0, corners.length)
      end
      context.framebuffer
    end
    same = lambda do |expected, actual|
      # The whole buffers would be a very long message.
      assert_equal expected.to_rgba_bytes.hash, actual.to_rgba_bytes.hash
      assert_equal expected.depth_buffer.hash, actual.depth_buffer.hash
    end
    strip = ->(list) { (0..(list.length - 3)).flat_map { |i| i.even? ? list[i, 3] : [list[i], list[i + 2], list[i + 1]] } }
    fan = ->(list) { (1..(list.length - 2)).flat_map { |i| [list[0], list[i], list[i + 1]] } }
    plain = (0...corners.length).to_a

    %i[none front back].product([true, false]).each do |cull, wireframe|
      options = { cull: cull, wireframe: wireframe }
      same.call(draw.call(:triangles, options, strip.call(plain)), draw.call(:triangle_strip, options))
      same.call(draw.call(:triangles, options, fan.call(plain)), draw.call(:triangle_fan, options))
      same.call(draw.call(:triangles, options, strip.call(order[2, 6])), draw.call(:triangle_strip, options, order, 6, 2))
      same.call(draw.call(:triangles, options, fan.call(order[2, 6])), draw.call(:triangle_fan, options, order, 6, 2))
      same.call(draw.call(:triangles, options, plain.first(9)), draw.call(:triangles, options))
    end
    # A front face has its corners counterclockwise, and edges are lines from each corner to the next.
    faces = plain.each_slice(3).select { |face| face.length == 3 }
    front, back = faces.partition { |face| winding(corners.values_at(*face)).positive? }
    assert_operator [front.length, back.length].min, :>, 0
    { none: front + back, back: front, front: back }.each do |cull, seen|
      sorted = faces & seen
      same.call(draw.call(:triangles, { cull: :none }, sorted.flatten), draw.call(:triangles, { cull: cull }))
      edges = sorted.flat_map { |a, b, c| [c, a, a, b, b, c] }
      same.call(draw.call(:lines, {}, edges), draw.call(:triangles, { cull: cull, wireframe: true }))
    end
  end

  test "textures sample the wrapped texels around the place, in the level of detail" do
    random = Random.new(5)
    places = { repeat: ->(size) { (0...size).to_a }, mirror: ->(size) { (0...size).to_a + (0...size).to_a.reverse } }
    [[5, 3], [4, 6], [1, 7]].each do |width, height|
      texture = Texture.from_rgba_bytes(width, height, random.bytes(width * height * 4))
      levels = [[width, height, texture.data.map(&:to_a)]]
      levels << smaller(*levels.last) while levels.last[0] > 1 || levels.last[1] > 1

      %i[repeat clamp mirror].product(%i[repeat clamp mirror], %i[nearest linear], [0, 0.5, 1, 1.9, 2, 3, 9, -1]).each do |wrap_s, wrap_t, filter, lod|
        texture.wrap_s = wrap_s
        texture.wrap_t = wrap_t
        texture.filter_mag = lod.positive? ? (%i[nearest linear] - [filter]).first : filter
        texture.filter_min = lod.positive? ? filter : (%i[nearest linear] - [filter]).first
        columns, rows, texels = levels[[lod.floor, 0].max] || levels.last
        texel = lambda do |x, y|
          x, y = [[x, columns, wrap_s], [y, rows, wrap_t]].map do |index, size, mode|
            mode == :clamp ? [[index, 0].max, size - 1].min : places[mode].call(size).then { |list| list[index % list.length] }
          end
          texels[(y * columns) + x]
        end
        u, v = Array.new(2) { random.rand(-2.5..2.5) }
        x = u * columns
        y = v * rows
        expected = if filter == :nearest
                     texel.call(x.floor, y.floor)
                   else
                     near = [(x - 0.5).floor, (y - 0.5).floor]
                     corners = [0, 1].product([0, 1]).map do |dx, dy|
                       weight = (1 - (x - 0.5 - near[0] - dx).abs) * (1 - (y - 0.5 - near[1] - dy).abs)
                       texel.call(near[0] + dx, near[1] + dy).map { |value| value * weight }
                     end
                     corners.transpose.map(&:sum)
                   end
        expected.zip(texture.sample(u, v, lod: lod).to_a) { |wanted, value| assert_in_delta wanted, value, 1e-9 }
      end
    end
  end

  test "blending and downsampling weigh each color by its alpha" do
    random = Random.new(6)
    400.times do
      below, above = Array.new(2) { [*random.bytes(3).bytes, [0, 255, random.rand(256)].sample(random: random)].map { |byte| byte / 255r } }
      { alpha: 1 - above[3], add: 1 }.each do |mode, kept|
        framebuffer = Framebuffer.from_rgba_bytes(1, 1, below.map { |value| (value * 255).to_i }.pack("C4"))
        framebuffer.write_pixel(0, 0, Larb::Color.new(*above.map(&:to_f)), 0.5, blend_mode: mode)
        covered = above[3] + (below[3] * kept)
        colors = above.zip(below).first(3).map { |new, old| ((new * above[3]) + (old * below[3] * kept)) / [covered, 1].min } if covered.positive?
        [*(colors || below.first(3)), covered].zip(framebuffer.to_rgba_bytes.bytes) do |wanted, byte|
          assert_in_delta [wanted, 1].min * 255, byte, 0.5000001
        end
      end
    end

    [[2, 255..255], [3, 0..255], [3, 254..255], [4, 0..1]].each do |factor, alphas|
      pixels = Array.new(factor * factor * 6) { [*random.bytes(3).bytes, random.rand(alphas)] }
      small = Framebuffer.from_rgba_bytes(factor * 3, factor * 2, pixels.flatten.pack("C*")).downsample(factor)
      assert_equal [3, 2], [small.width, small.height]
      small.to_rgba_bytes.bytes.each_slice(4).with_index do |result, index|
        block = pixels.each_with_index.select { |_, i| [i % (factor * 3) / factor, i / (factor * 3) / factor] == [index % 3, index / 3] }.map(&:first)
        weight = block.sum(&:last)
        wanted = [*(0..2).map { |channel| weight.zero? ? 0 : block.sum { |pixel| pixel[channel] * pixel[3] } / weight.to_r }, weight.to_r / block.length]
        wanted.zip(result) { |value, byte| assert_in_delta value, byte, 0.5 }
      end
    end
  end

  private

  def clip_position(random, round)
    w = random.rand(0.5..3.0)
    w = -w if round % 5 == 4 && random.rand < 0.4
    reach = 1.0 + (round % 3)
    [random.rand(-reach..reach) * w, random.rand(-reach..reach) * w, random.rand(-1.2..1.2) * w, w]
  end

  # The attributes repeat the position in clip space, so that they tell the place of the pixel.
  def shade(input, output, factors)
    clip = input[:clip]
    sum = factors.zip([clip.x, clip.y, clip.z, clip.w]).sum { |factor, value| factor * value }
    expected = [sum, clip.x, clip.y, clip.y, clip.z, clip.w, clip.w, clip.z, clip.y, clip.x, clip.x, clip.y, clip.z, clip.w, clip.x, 1.0]
    actual = [input[:sum], input[:pair].x, input[:pair].y, input[:three].x, input[:three].y, input[:three].z,
              *input[:color].to_a, *input[:list], input[:one]]
    assert_in_delta 0.0, expected.zip(actual).map { |wanted, value| (wanted - value).abs }.max, 1e-9
    output.color = Larb::Color.new(((clip.x / clip.w) + 1) / 2, ((clip.y / clip.w) + 1) / 2, 0.5, 1)
  end

  def context_for(bias: 0.0, cull: :none, wireframe: false, size: 1, &shade)
    context = Context.new(width: WIDTH, height: HEIGHT)
    context.bind_pipeline(Pipeline.create do
      self.cull_mode = cull
      self.depth_bias = bias
      self.wireframe = wireframe
      self.point_size = size
      vertex { |input, _uniforms, output| input.to_h.each { |name, value| output[name] = value } }
      fragment { |input, _uniforms, output| shade.call(input, output) }
    end)
    context
  end

  # The position in clip space of the center of a pixel.
  def at_pixel(x, y, z = 0.0)
    [((x + 0.5) * 2.0 / WIDTH) - 1, 1 - ((y + 0.5) * 2.0 / HEIGHT), z, 1.0]
  end

  def positions(corners)
    layout = VertexLayout.new do
      attribute :position, 4
      attribute :height, 1
    end
    VertexBuffer.from_array(layout, corners.map { |corner| { position: corner, height: corner[2] } })
  end

  def drawn(context)
    each_pixel.reject { |x, y| context.framebuffer.get_depth(x, y).infinite? }
  end

  def winding(corners)
    (ax, ay), (bx, by), (cx, cy) = corners
    ((bx - ax) * (cy - ay)) - ((by - ay) * (cx - ax))
  end

  def add_vertices(context, corners, factors)
    layout = VertexLayout.new do
      attribute :position, 4
      attribute :clip, 4
      attribute :sum, 1
      attribute :pair, 2
      attribute :three, 3
      attribute :color, 4
      attribute :list, 5
      attribute :one, 1
    end
    vertices = corners.map do |x, y, z, w|
      { position: [x, y, z, w], clip: [x, y, z, w], sum: factors.zip([x, y, z, w]).sum { |a, b| a * b }, pair: [x, y],
        three: [y, z, w], color: [w, z, y, x], list: [x, y, z, w, x], one: 1 }
    end
    context.bind_vertex_buffer(VertexBuffer.from_array(layout, vertices))
  end

  def each_pixel(&block)
    Array.new(WIDTH) { |x| x }.product(Array.new(HEIGHT) { |y| y }).each(&block)
  end

  # Cramer's rule for the weights of three columns that add up to the target.
  def solve(columns, target)
    determinant = ->((a, b, c), (d, e, f), (g, h, i)) { (a * ((e * i) - (f * h))) - (d * ((b * i) - (c * h))) + (g * ((b * f) - (c * e))) }
    whole = determinant.call(*columns)
    return if whole.abs < 1e-6

    columns.each_index.map { |index| determinant.call(*columns.each_with_index.map { |column, i| i == index ? target : column }) / whole }
  end

  # The next level of a texture: every texel is the average of the area that it covers.
  def smaller(width, height, texels)
    sizes = [width, height].map { |size| [size / 2, 1].max }
    parts = [width, height].zip(sizes).map do |size, count|
      Array.new(count) { |i| Array.new(size) { |k| [[k + 1, Rational((i + 1) * size, count)].min - [k, Rational(i * size, count)].max, 0].max } }
    end
    averages = parts[1].product(parts[0]).map do |rows, columns|
      weights = rows.product(columns).map { |a, b| (a * b).to_f }
      texels.zip(weights).map { |color, weight| color.map { |value| value * weight } }.transpose.map { |values| values.sum / weights.sum }
    end
    [*sizes, averages]
  end
end
