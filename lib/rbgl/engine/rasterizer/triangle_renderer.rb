# frozen_string_literal: true

module RBGL
  module Engine
    class Rasterizer
      class TriangleRenderer
        SMALLEST_POSITIVE_WEIGHT = 0.0.next_float
        # Edge values of corners on this grid are exact in images of up to 16384 pixels per side. Without rounding errors,
        # the triangles on both sides of an edge agree on every pixel center.
        STEPS_PER_PIXEL = 4096.0
        private_constant :SMALLEST_POSITIVE_WEIGHT, :STEPS_PER_PIXEL

        def initialize(framebuffer, interpolator:, viewport_transform:, edge_function:)
          @framebuffer = framebuffer
          @interpolator = interpolator
          @viewport_transform = viewport_transform
          @edge_function = edge_function
        end

        # Calculates the screen position of each vertex once during the block, in which the vertices must not change.
        def share_vertices
          @screen_positions = {}.compare_by_identity
          yield
        ensure
          @screen_positions = nil
        end

        def rasterize(v0, v1, v2, fragment_shader, uniforms, state)
          p0 = screen_position(v0)
          p1 = screen_position(v1)
          p2 = screen_position(v2)

          area = @edge_function.call(p0, p1, p2)
          return if area.abs < 1e-10
          return if culled?(area, state[:cull_mode])

          min_x, max_x, min_y, max_y = bounds(p0, p1, p2)
          inv_area = 1.0 / area
          inverse_w0 = @interpolator.inverse_clip_w(v0[:position])
          inverse_w1 = @interpolator.inverse_clip_w(v1[:position])
          inverse_w2 = @interpolator.inverse_clip_w(v2[:position])
          interpolation_plan = attributes = fragment_output = nil

          x = min_x + 0.5
          y = min_y + 0.5
          row_w0 = edge_value(p1, p2, x, y)
          row_w1 = edge_value(p2, p0, x, y)
          row_w2 = edge_value(p0, p1, x, y)
          x_step0 = p2.y - p1.y
          x_step1 = p0.y - p2.y
          x_step2 = p1.y - p0.y
          y_step0 = p1.x - p2.x
          y_step1 = p2.x - p0.x
          y_step2 = p0.x - p1.x
          positive_area = area.positive?
          unless positive_area
            inv_area = -inv_area
            row_w0 = -row_w0
            row_w1 = -row_w1
            row_w2 = -row_w2
            x_step0 = -x_step0
            x_step1 = -x_step1
            x_step2 = -x_step2
            y_step0 = -y_step0
            y_step1 = -y_step1
            y_step2 = -y_step2
          end
          min_w0 = minimum_weight(p1, p2, positive_area)
          min_w1 = minimum_weight(p2, p0, positive_area)
          min_w2 = minimum_weight(p0, p1, positive_area)
          z0 = p0.z
          z1 = p1.z
          z2 = p2.z
          depth_test = state[:depth_test]
          depth_write = state[:depth_write]
          blend_mode = state[:blend_mode]
          depth_buffer = @framebuffer.depth_buffer
          width = @framebuffer.width

          pixel_y = min_y
          while pixel_y <= max_y
            w0 = row_w0
            w1 = row_w1
            w2 = row_w2
            entered = false
            pixel_x = min_x
            while pixel_x <= max_x
              if w0 >= min_w0 && w1 >= min_w1 && w2 >= min_w2
                entered = true
                screen_w0 = w0 * inv_area
                screen_w1 = w1 * inv_area
                screen_w2 = w2 * inv_area
                depth = (z0 * screen_w0) + (z1 * screen_w1) + (z2 * screen_w2)
                unless depth_test && depth >= depth_buffer[(pixel_y * width) + pixel_x]
                  # Many small triangles cover no pixel center, or are hidden.
                  unless interpolation_plan
                    interpolation_plan = @interpolator.prepare_triangle(v0, v1, v2)
                    attributes = ShaderIO.new
                    fragment_output = ShaderIO.new
                  end
                  corrected_w0 = screen_w0 * inverse_w0
                  corrected_w1 = screen_w1 * inverse_w1
                  corrected_w2 = screen_w2 * inverse_w2
                  total = corrected_w0 + corrected_w1 + corrected_w2
                  unless total.zero?
                    corrected_w0 /= total
                    corrected_w1 /= total
                    corrected_w2 /= total
                  end
                  @interpolator.interpolate_triangle(
                    interpolation_plan, corrected_w0, corrected_w1, corrected_w2, result: attributes
                  )
                  shaded = fragment_shader.process(attributes, uniforms, output: fragment_output)
                  if shaded
                    @framebuffer.write_pixel(
                      pixel_x, pixel_y, shaded[:color], depth,
                      depth_test: depth_test, depth_write: depth_write, blend_mode: blend_mode
                    )
                  end
                end
              elsif entered
                break
              end
              w0 += x_step0
              w1 += x_step1
              w2 += x_step2
              pixel_x += 1
            end
            row_w0 += y_step0
            row_w1 += y_step1
            row_w2 += y_step2
            pixel_y += 1
          end
        end

        private

        def screen_position(vertex)
          return calculate_screen_position(vertex) unless @screen_positions

          @screen_positions[vertex] ||= calculate_screen_position(vertex)
        end

        def calculate_screen_position(vertex)
          point = @viewport_transform.call(vertex[:position])
          Larb::Vec3.new(
            (point.x * STEPS_PER_PIXEL).round / STEPS_PER_PIXEL,
            (point.y * STEPS_PER_PIXEL).round / STEPS_PER_PIXEL,
            point.z
          )
        end

        def bounds(p0, p1, p2)
          min_x = [p0.x, p1.x, p2.x].min.floor.clamp(0, @framebuffer.width - 1)
          max_x = [p0.x, p1.x, p2.x].max.ceil.clamp(0, @framebuffer.width - 1)
          min_y = [p0.y, p1.y, p2.y].min.floor.clamp(0, @framebuffer.height - 1)
          max_y = [p0.y, p1.y, p2.y].max.ceil.clamp(0, @framebuffer.height - 1)
          [min_x, max_x, min_y, max_y]
        end

        def edge_value(a, b, x, y)
          ((x - a.x) * (b.y - a.y)) - ((y - a.y) * (b.x - a.x))
        end

        # A pixel center exactly on an edge belongs to only one of the triangles sharing it.
        def minimum_weight(start_point, end_point, positive_area)
          inclusive_edge?(start_point, end_point, positive_area) ? 0.0 : SMALLEST_POSITIVE_WEIGHT
        end

        def inclusive_edge?(start_point, end_point, positive_area)
          dx = end_point.x - start_point.x
          dy = end_point.y - start_point.y
          dx = -dx if positive_area
          dy = -dy if positive_area
          dy.positive? || (dy.zero? && dx.positive?)
        end

        def culled?(area, cull_mode)
          case cull_mode
          when :back then area < 0
          when :front then area > 0
          else false
          end
        end
      end
    end
  end
end
