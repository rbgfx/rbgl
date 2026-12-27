# frozen_string_literal: true

module RBGL
  module Engine
    class Pipeline
      VALID_CULL_MODES = %i[none front back].freeze
      VALID_BLEND_MODES = %i[none alpha add].freeze

      attr_accessor :vertex_shader, :fragment_shader
      attr_reader :depth_test, :depth_write, :cull_mode, :blend_mode, :point_size, :wireframe, :depth_bias

      def initialize
        @vertex_shader = nil
        @fragment_shader = nil
        self.depth_test = true
        self.depth_write = true
        self.cull_mode = :back
        self.blend_mode = :none
        self.point_size = 1
        self.wireframe = false
        self.depth_bias = 0.0
      end

      def self.create(&block)
        pipeline = new
        pipeline.instance_eval(&block) if block_given?
        pipeline
      end

      def vertex(&block)
        @vertex_shader = VertexShader.new(&block)
      end

      def fragment(&block)
        @fragment_shader = FragmentShader.new(&block)
      end

      def depth_test=(value)
        @depth_test = validate_boolean!(:depth_test, value)
      end

      def depth_write=(value)
        @depth_write = validate_boolean!(:depth_write, value)
      end

      # Draws only the edges of triangles.
      def wireframe=(value)
        @wireframe = validate_boolean!(:wireframe, value)
      end

      # Moves what is drawn toward the camera with a negative number, and away from it with a positive one.
      # Depths go from 0 to 1.
      def depth_bias=(value)
        raise ArgumentError, "depth_bias must be a finite number" unless value.is_a?(Numeric) && value.real? && value.finite?

        @depth_bias = value.to_f
      end

      def cull_mode=(value)
        @cull_mode = validate_enum!(:cull_mode, value, VALID_CULL_MODES)
      end

      def blend_mode=(value)
        @blend_mode = validate_enum!(:blend_mode, value, VALID_BLEND_MODES)
      end

      def point_size=(value)
        unless value.is_a?(Integer) && value.positive?
          raise ArgumentError, "point_size must be a positive Integer"
        end

        @point_size = value
      end

      private

      def validate_boolean!(name, value)
        return value if value == true || value == false

        raise ArgumentError, "#{name} must be true or false"
      end

      def validate_enum!(name, value, allowed_values)
        return value if allowed_values.include?(value)

        raise ArgumentError, "#{name} must be one of: #{allowed_values.join(', ')}"
      end
    end
  end
end
