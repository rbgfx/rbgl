# frozen_string_literal: true

module RBGL
  module GUI
    # Resizes a picture of 4 bytes per pixel to the nearest source pixels.
    class PictureScaler
      BLACK = "\x00\x00\x00\xFF".b.freeze
      private_constant :BLACK

      # The largest centered [x, y, width, height] in the target that keeps the proportions of the source.
      def self.viewport(source_width, source_height, target_width, target_height)
        scale = [target_width.fdiv(source_width), target_height.fdiv(source_height)].min
        width = (source_width * scale).round.clamp(1, target_width)
        height = (source_height * scale).round.clamp(1, target_height)
        [(target_width - width) / 2, (target_height - height) / 2, width, height]
      end

      # Fills the target, or only a viewport of it, and leaves the rest black. Scaling costs more than the conversion of
      # a framebuffer, so a still picture reuses the result.
      def scale(bytes, *layout)
        source, source_layout, scaled = @scaling
        return scaled if source_layout == layout && source == bytes

        scaled = scale_rows(bytes, *layout).freeze
        @scaling = [bytes.dup, layout, scaled].freeze
        scaled
      end

      private

      def scale_rows(bytes, source_width, source_height, target_width, target_height, viewport = nil)
        left, top, width, height = viewport || [0, 0, target_width, target_height]
        columns = Array.new(width) { |x| x * source_width / width }
        left_bar = BLACK * left
        right_bar = BLACK * (target_width - left - width)
        scaled = String.new(capacity: target_width * target_height * 4, encoding: Encoding::BINARY)
        scaled << (BLACK * (target_width * top))
        row = nil
        row_y = nil
        height.times do |y|
          source_y = y * source_height / height
          unless source_y == row_y
            pixels = bytes.unpack("@#{source_y * source_width * 4}L#{source_width}")
            row = left_bar + pixels.values_at(*columns).pack("L*") + right_bar
            row_y = source_y
          end
          scaled << row
        end
        scaled << (BLACK * (target_width * (target_height - top - height)))
      end
    end
  end
end
