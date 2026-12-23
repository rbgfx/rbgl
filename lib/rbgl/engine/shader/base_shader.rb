# frozen_string_literal: true

module RBGL
  module Engine
    class BaseShader
      include ShaderBuiltins

      # Not a StandardError, so a shader's own rescue cannot swallow it.
      class Discard < Exception # rubocop:disable Lint/InheritException
      end
      NO_BACKTRACE = [].freeze
      private_constant :Discard, :NO_BACKTRACE

      def initialize(&block)
        @process_block = block
      end

      # Returns nil when a fragment shader discards the fragment.
      def process(input, uniforms, output: nil)
        output ||= ShaderIO.new
        output.clear

        instance_exec(input, uniforms, output, &@process_block)
        finalize_output(output)
      rescue Discard
        nil
      end

      def self.create(&block)
        new(&block)
      end

      private

      def finalize_output(output)
        output
      end
    end

    class VertexShader < BaseShader
      private

      def finalize_output(output)
        raise "VertexShader must set output.position" unless output[:position]

        output
      end
    end

    class FragmentShader < BaseShader
      def discard
        raise Discard, "discard", NO_BACKTRACE
      end

      private

      def finalize_output(output)
        output[:color] ||= Larb::Color.white

        output
      end
    end
  end
end
