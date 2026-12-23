# frozen_string_literal: true

module RBGL
  module Engine
    class ClipSpaceClipper
      CLIP_PLANES = [
        ->(position) { position.x + position.w },
        ->(position) { position.w - position.x },
        ->(position) { position.y + position.w },
        ->(position) { position.w - position.y },
        ->(position) { position.z + position.w },
        ->(position) { position.w - position.z }
      ].freeze

      def clip(v0, v1, v2)
        polygon = [v0, v1, v2].map { |vertex| normalize_vertex(vertex) }
        outcodes = polygon.map { |vertex| outcode(vertex) }
        return [polygon] if outcodes.reduce(:|).zero?
        return [] unless outcodes.reduce(:&).zero?

        CLIP_PLANES.each do |plane|
          polygon = clip_against_plane(polygon, plane)
          return [] if polygon.empty?
        end

        triangulate(polygon)
      end

      def clip_line(v0, v1)
        segment = [duplicate_vertex(v0), duplicate_vertex(v1)]

        CLIP_PLANES.each do |plane|
          segment = clip_segment_against_plane(segment, plane)
          return nil unless segment
        end

        segment
      end

      def visible_point?(vertex)
        CLIP_PLANES.all? { |plane| signed_distance(vertex, plane) >= 0 }
      end

      def clip_point(vertex)
        point = normalize_vertex(vertex)
        visible_point?(point) ? point : nil
      end

      private

      def clip_against_plane(vertices, plane)
        clipped = []
        return clipped if vertices.empty?

        previous_vertex = vertices.last
        previous_distance = signed_distance(previous_vertex, plane)

        vertices.each do |current_vertex|
          current_distance = signed_distance(current_vertex, plane)
          current_inside = current_distance >= 0
          previous_inside = previous_distance >= 0

          if current_inside != previous_inside
            clipped << interpolate_vertex(previous_vertex, current_vertex, previous_distance, current_distance)
          end

          clipped << duplicate_vertex(current_vertex) if current_inside

          previous_vertex = current_vertex
          previous_distance = current_distance
        end

        clipped
      end

      def triangulate(polygon)
        return [] if polygon.size < 3

        polygon[1..].each_cons(2).map do |v1, v2|
          [duplicate_vertex(polygon.first), duplicate_vertex(v1), duplicate_vertex(v2)]
        end
      end

      def clip_segment_against_plane(segment, plane)
        start_vertex, finish_vertex = segment
        start_distance = signed_distance(start_vertex, plane)
        finish_distance = signed_distance(finish_vertex, plane)
        start_inside = start_distance >= 0
        finish_inside = finish_distance >= 0

        return [start_vertex, finish_vertex] if start_inside && finish_inside
        return nil unless start_inside || finish_inside

        intersection = interpolate_vertex(start_vertex, finish_vertex, start_distance, finish_distance)
        start_inside ? [start_vertex, intersection] : [intersection, finish_vertex]
      end

      def interpolate_vertex(start_vertex, finish_vertex, start_distance, finish_distance)
        denominator = start_distance - finish_distance
        t = denominator.zero? ? 0.0 : start_distance / denominator
        result = ShaderIO.new

        interpolated_keys(start_vertex, finish_vertex).each do |key|
          start_value = start_vertex[key]
          finish_value = finish_vertex[key]
          result[key] = interpolate_value(start_value, finish_value, t)
        end

        result
      end

      def duplicate_vertex(vertex)
        ShaderIO.new(vertex.to_h).tap do |copy|
          copy[:position] = clip_position(vertex) if vertex[:position].is_a?(Larb::Vec2)
        end
      end

      def normalize_vertex(vertex)
        vertex[:position].is_a?(Larb::Vec2) ? duplicate_vertex(vertex) : vertex
      end

      def interpolated_keys(start_vertex, finish_vertex)
        (start_vertex.to_h.keys + finish_vertex.to_h.keys).uniq
      end

      def interpolate_value(start_value, finish_value, t)
        return finish_value if start_value.nil?
        return start_value if finish_value.nil?

        case start_value
        when Numeric
          start_value + ((finish_value - start_value) * t)
        when Larb::Vec2, Larb::Vec3, Larb::Vec4, Larb::Color
          start_value.lerp(finish_value, t)
        when Array
          return nearest_value(start_value, finish_value, t) unless numeric_arrays?(start_value, finish_value)

          start_value.zip(finish_value).map { |start, finish| start + ((finish - start) * t) }
        else
          nearest_value(start_value, finish_value, t)
        end
      end

      def nearest_value(start_value, finish_value, t)
        t < 0.5 ? start_value : finish_value
      end

      def numeric_arrays?(start_value, finish_value)
        finish_value.is_a?(Array) && start_value.size == finish_value.size &&
          start_value.all?(Numeric) && finish_value.all?(Numeric)
      end

      def signed_distance(vertex, plane)
        plane.call(clip_position(vertex))
      end

      def outcode(vertex)
        position = clip_position(vertex)
        x = position.x
        y = position.y
        z = position.z
        w = position.w
        code = 0
        code |= 1 if x + w < 0
        code |= 2 if w - x < 0
        code |= 4 if y + w < 0
        code |= 8 if w - y < 0
        code |= 16 if z + w < 0
        code |= 32 if w - z < 0
        code
      end

      def clip_position(vertex)
        position = vertex[:position]

        case position
        when Larb::Vec4 then position
        when Larb::Vec3 then Larb::Vec4.new(position.x, position.y, position.z, 1.0)
        when Larb::Vec2 then Larb::Vec4.new(position.x, position.y, 0.0, 1.0)
        else
          raise ArgumentError, "Unsupported clip position type: #{position.class}"
        end
      end
    end
  end
end
