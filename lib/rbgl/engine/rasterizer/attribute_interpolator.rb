# frozen_string_literal: true

module RBGL
  module Engine
    class Rasterizer
      class AttributeInterpolator
        def interpolate(vertices, weights)
          interpolate_prepared(prepare(vertices), weights, result: ShaderIO.new)
        end

        def prepare(vertices)
          interpolated_keys(vertices).filter_map do |key|
            values = vertices.map { |vertex| vertex[key] }
            [key, *values] unless values.any?(&:nil?)
          end
        end

        def prepare_triangle(v0, v1, v2)
          prepare([v0, v1, v2]).map do |key, a, b, c|
            case a
            when Larb::Vec2 then [key, :vec2, a.x, b.x, c.x, a.y, b.y, c.y]
            when Larb::Vec3 then [key, :vec3, a.x, b.x, c.x, a.y, b.y, c.y, a.z, b.z, c.z]
            when Larb::Vec4 then [key, :vec4, a.x, b.x, c.x, a.y, b.y, c.y, a.z, b.z, c.z, a.w, b.w, c.w]
            when Larb::Color then [key, :color, a.r, b.r, c.r, a.g, b.g, c.g, a.b, b.b, c.b, a.a, b.a, c.a]
            when Numeric then [key, :scalar, a, b, c]
            when Array then [key, numeric_arrays?(a, b, c) ? :array : :constant, a, b, c]
            else [key, :constant, a]
            end
          end
        end

        def interpolate_prepared(plan, weights, result:)
          result.clear
          plan.each do |entry|
            result[entry[0]] = interpolate_values(entry.drop(1), weights)
          end
          result
        end

        def interpolate_triangle(plan, w0, w1, w2, result:)
          result.clear
          plan.each do |key, kind, x0, x1, x2, y0, y1, y2, z0, z1, z2, q0, q1, q2|
            result[key] =
              case kind
              when :vec3
                Larb::Vec3.new(
                  (x0 * w0) + (x1 * w1) + (x2 * w2),
                  (y0 * w0) + (y1 * w1) + (y2 * w2),
                  (z0 * w0) + (z1 * w1) + (z2 * w2)
                )
              when :vec2
                Larb::Vec2.new((x0 * w0) + (x1 * w1) + (x2 * w2), (y0 * w0) + (y1 * w1) + (y2 * w2))
              when :color, :vec4
                (kind == :color ? Larb::Color : Larb::Vec4).new(
                  (x0 * w0) + (x1 * w1) + (x2 * w2),
                  (y0 * w0) + (y1 * w1) + (y2 * w2),
                  (z0 * w0) + (z1 * w1) + (z2 * w2),
                  (q0 * w0) + (q1 * w1) + (q2 * w2)
                )
              when :scalar then (x0 * w0) + (x1 * w1) + (x2 * w2)
              when :array then array([x0, x1, x2], [w0, w1, w2])
              else x0
              end
          end
          result
        end

        def interpolate_line(plan, w0, w1, result:)
          result.clear
          plan.each do |key, a, b|
            result[key] = interpolate_two(a, b, w0, w1)
          end
          result
        end

        def interpolate_values(values, weights)
          first = values.first

          case first
          when Larb::Vec2
            vector2(values, weights)
          when Larb::Vec3
            vector3(values, weights)
          when Larb::Vec4
            vector4(values, weights)
          when Larb::Color
            color(values, weights)
          when Array
            numeric_arrays?(*values) ? array(values, weights) : first
          when Numeric
            scalar(values, weights)
          else
            first
          end
        end

        def interpolate_depth(depths, weights)
          scalar(depths, weights)
        end

        def perspective_correct_weights(positions, weights)
          corrected = positions.zip(weights).map do |position, weight|
            weight * inverse_clip_w(position)
          end
          total = corrected.sum
          return weights if total.zero?

          corrected.map { |weight| weight / total }
        end

        def inverse_clip_w(position)
          return 1.0 unless position.is_a?(Larb::Vec4)
          return 1.0 if position.w.zero?

          1.0 / position.w
        end

        private

        def interpolate_two(a, b, w0, w1)
          case a
          when Larb::Vec2
            Larb::Vec2.new((a.x * w0) + (b.x * w1), (a.y * w0) + (b.y * w1))
          when Larb::Vec3
            Larb::Vec3.new((a.x * w0) + (b.x * w1), (a.y * w0) + (b.y * w1), (a.z * w0) + (b.z * w1))
          when Larb::Vec4
            Larb::Vec4.new(
              (a.x * w0) + (b.x * w1),
              (a.y * w0) + (b.y * w1),
              (a.z * w0) + (b.z * w1),
              (a.w * w0) + (b.w * w1)
            )
          when Larb::Color
            Larb::Color.new(
              (a.r * w0) + (b.r * w1),
              (a.g * w0) + (b.g * w1),
              (a.b * w0) + (b.b * w1),
              (a.a * w0) + (b.a * w1)
            )
          when Array then numeric_arrays?(a, b) ? array([a, b], [w0, w1]) : a
          when Numeric then (a * w0) + (b * w1)
          else a
          end
        end

        def interpolated_keys(vertices)
          vertices.flat_map(&:keys).uniq - [:position]
        end

        def scalar(values, weights)
          values.zip(weights).sum { |value, weight| value * weight }
        end

        def array(values, weights)
          values.transpose.map { |components| scalar(components, weights) }
        end

        def numeric_arrays?(*values)
          size = values.first.size
          values.all? { |value| value.is_a?(Array) && value.size == size && value.all?(Numeric) }
        end

        def vector2(values, weights)
          Larb::Vec2.new(
            scalar(values.map(&:x), weights),
            scalar(values.map(&:y), weights)
          )
        end

        def vector3(values, weights)
          Larb::Vec3.new(
            scalar(values.map(&:x), weights),
            scalar(values.map(&:y), weights),
            scalar(values.map(&:z), weights)
          )
        end

        def vector4(values, weights)
          Larb::Vec4.new(
            scalar(values.map(&:x), weights),
            scalar(values.map(&:y), weights),
            scalar(values.map(&:z), weights),
            scalar(values.map(&:w), weights)
          )
        end

        def color(values, weights)
          Larb::Color.new(
            scalar(values.map(&:r), weights),
            scalar(values.map(&:g), weights),
            scalar(values.map(&:b), weights),
            scalar(values.map(&:a), weights)
          )
        end

      end
    end
  end
end
