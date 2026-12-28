# frozen_string_literal: true

module RBGL
  module Engine
    class Context
      attr_reader :framebuffer, :rasterizer

      def initialize(width:, height:)
        @framebuffer = Framebuffer.new(width, height)
        @rasterizer = Rasterizer.new(@framebuffer)
        @clipper = ClipSpaceClipper.new
        @pipeline = nil
        @uniforms = Uniforms.new
        @vertex_buffer = nil
        @index_buffer = nil
        @viewport = nil
      end

      # The default output would hold every pixel.
      def inspect = "#<#{self.class} #{@framebuffer.width}x#{@framebuffer.height}>"

      def bind_pipeline(pipeline)
        @pipeline = pipeline
      end

      def bind_vertex_buffer(buffer)
        @vertex_buffer = buffer
      end

      def bind_index_buffer(buffer)
        @index_buffer = buffer
      end

      def set_uniform(name, value)
        @uniforms[name] = value
      end

      def set_uniforms(hash)
        hash.each { |k, v| @uniforms[k] = v }
      end

      # Inside of the block, `clear`, `aspect_ratio`, and everything drawn apply to this part of the image, in pixels
      # from its top left corner.
      def viewport(x, y, width, height)
        unless [x, y, width, height].all?(Integer) && width.positive? && height.positive?
          raise ArgumentError, "A viewport needs four Integers: x, y, and a positive width and height"
        end

        previous = @viewport
        whole = @rasterizer.viewport
        @viewport = @rasterizer.viewport = { x: x, y: y, width: width, height: height }.freeze
        yield
      ensure
        @viewport = previous
        @rasterizer.viewport = whole if whole
      end

      def clear(color: Larb::Color.black, depth: Float::INFINITY)
        return @framebuffer.clear_area(**@viewport, color: color, depth: depth) if @viewport

        @framebuffer.clear(color: color, depth: depth)
      end

      def resize(width:, height:)
        @framebuffer.resize(width, height)
        @rasterizer.resize(width, height)
      end

      def draw_arrays(mode, first, count)
        validate_draw_state!
        validate_draw_range!(first, count, @vertex_buffer.vertex_count)
        draw_vertices(mode, first...(first + count))
      end

      def draw_elements(mode, count, offset = 0)
        validate_draw_state!(indexed: true)
        all_indices = @index_buffer.indices
        validate_draw_range!(offset, count, all_indices.size)
        indices = all_indices[offset, count]
        invalid_index = indices.find { |index| index >= @vertex_buffer.vertex_count }
        raise ArgumentError, "Vertex index out of bounds: #{invalid_index}" if invalid_index

        @rasterizer.share_vertices { draw_vertices(mode, indices, vertex_cache: {}) }
      end

      def width
        @framebuffer.width
      end

      def height
        @framebuffer.height
      end

      def aspect_ratio
        @viewport ? @viewport[:width].to_f / @viewport[:height] : width.to_f / height
      end

      private

      def validate_draw_state!(indexed: false)
        raise "No pipeline bound" unless @pipeline
        raise "The pipeline has no vertex stage" unless @pipeline.vertex_shader
        raise "The pipeline has no fragment stage" unless @pipeline.fragment_shader
        raise "No vertex buffer bound" unless @vertex_buffer
        raise "No index buffer bound" if indexed && !@index_buffer
      end

      def validate_draw_range!(offset, count, limit)
        unless offset.is_a?(Integer) && count.is_a?(Integer) && offset >= 0 && count >= 0
          raise ArgumentError, "Draw offset and count must be non-negative Integers"
        end
        return if offset + count <= limit

        raise ArgumentError, "Draw range exceeds available data"
      end

      def draw_vertices(mode, indices, vertex_cache: nil)
        @rasterizer.depth_bias = @pipeline.depth_bias
        each_primitive(mode, indices) do |primitive_indices|
          primitive = primitive_indices.map { |index| fetch_vertex(index, vertex_cache) }
          draw_primitive(mode, primitive)
        end
      end

      def each_primitive(mode, vertices)
        return enum_for(:each_primitive, mode, vertices) unless block_given?

        vertices = vertices.to_a unless vertices.respond_to?(:[])

        case mode
        when :triangles
          each_slice(vertices, 3) { |triangle| yield triangle }
        when :lines
          each_slice(vertices, 2) { |line| yield line }
        when :points
          vertices.each { |vertex| yield [vertex] }
        when :triangle_strip
          (0...(vertices.size - 2)).each do |index|
            if index.even?
              yield [vertices[index], vertices[index + 1], vertices[index + 2]]
            else
              yield [vertices[index], vertices[index + 2], vertices[index + 1]]
            end
          end
        when :triangle_fan
          (1...(vertices.size - 1)).each do |index|
            yield [vertices[0], vertices[index], vertices[index + 1]]
          end
        else
          raise ArgumentError, "Unsupported primitive mode: #{mode}"
        end
      end

      def each_slice(vertices, size)
        vertices.each_slice(size) do |primitive|
          next unless primitive.size == size

          yield primitive
        end
      end

      def draw_primitive(mode, primitive)
        case mode
        when :lines
          draw_line(*primitive)
        when :points
          draw_point(primitive.first)
        else
          draw_triangle(*primitive)
        end
      end

      def process_vertex(index)
        input = @vertex_buffer.get_vertex(index)
        return nil unless input

        input_io = ShaderIO.new
        input.each { |k, v| input_io[k] = v }

        @pipeline.vertex_shader.process(input_io, @uniforms)
      end

      def fetch_vertex(index, vertex_cache)
        return process_vertex(index) unless vertex_cache
        return vertex_cache[index] if vertex_cache.key?(index)

        vertex_cache[index] = process_vertex(index)
      end

      def draw_triangle(v0, v1, v2)
        return unless v0 && v1 && v2
        return draw_edges(v0, v1, v2) if @pipeline.wireframe

        clip_triangle(v0, v1, v2).each do |triangle|
          @rasterizer.rasterize_triangle(
            *triangle,
            @pipeline.fragment_shader,
            @uniforms,
            **rasterizer_state
          )
        end
      end

      # The edges are clipped one by one, so that a cut triangle gets no edge along the border of the image.
      def draw_edges(*vertices)
        return if culled?(*vertices.map { |vertex| vertex[:position] })

        vertices.each_with_index { |vertex, index| draw_line(vertices[index - 1], vertex) }
      end

      # The sign of this determinant tells the winding also for triangles that reach behind the camera.
      def culled?(*positions)
        return false if @pipeline.cull_mode == :none

        a, b, c = positions.map { |position| Larb::Vec3.new(position.x, position.y, position.is_a?(Larb::Vec4) ? position.w : 1) }
        winding = a.dot(b.cross(c))
        @pipeline.cull_mode == :back ? winding <= 0 : winding >= 0
      end

      def draw_line(v0, v1)
        return unless v0 && v1
        clipped = clip_line(v0, v1)
        return unless clipped

        @rasterizer.rasterize_line(*clipped, @pipeline.fragment_shader, @uniforms, **rasterizer_state)
      end

      def draw_point(v)
        return unless v
        clipped = @clipper.clip_point(v)
        return unless clipped

        @rasterizer.rasterize_point(
          clipped,
          @pipeline.fragment_shader,
          @uniforms,
          size: @pipeline.point_size,
          depth_test: @pipeline.depth_test,
          depth_write: @pipeline.depth_write,
          blend_mode: @pipeline.blend_mode
        )
      end

      def clip_triangle(v0, v1, v2)
        @clipper.clip(v0, v1, v2)
      end

      def clip_line(v0, v1)
        @clipper.clip_line(v0, v1)
      end

      def clip_triangle?(v0, v1, v2)
        clip_triangle(v0, v1, v2).empty?
      end

      def point_visible?(vertex)
        @clipper.visible_point?(vertex)
      end

      def rasterizer_state
        {
          cull_mode: @pipeline.cull_mode,
          depth_test: @pipeline.depth_test,
          depth_write: @pipeline.depth_write,
          blend_mode: @pipeline.blend_mode
        }
      end
    end
  end
end
