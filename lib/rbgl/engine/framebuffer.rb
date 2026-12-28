# frozen_string_literal: true

module RBGL
  module Engine
    class Framebuffer
      OPAQUE_BLACK = 0xFF000000
      BYTE_TEXT = Array.new(256) { |byte| byte.to_s.freeze }.freeze
      private_constant :OPAQUE_BLACK, :BYTE_TEXT

      attr_reader :width, :height, :depth_buffer

      def self.from_rgba_bytes(width, height, buffer)
        new(width, height).tap { |framebuffer| framebuffer.send(:load_rgba_bytes, buffer) }
      end

      def self.from_bgra_bytes(width, height, buffer)
        new(width, height).tap { |framebuffer| framebuffer.send(:load_bgra_bytes, buffer) }
      end

      def initialize(width, height)
        resize(width, height)
      end

      def resize(width, height)
        validate_dimensions!(width, height)
        pixels = Array.new(width * height, pack_color(Larb::Color.black))
        depth_buffer = Array.new(width * height, Float::INFINITY)

        @width = width
        @height = height
        @pixels = pixels
        @depth_buffer = depth_buffer
      end

      # The default output would hold every pixel.
      def inspect = "#<#{self.class} #{width}x#{height}>"

      def color_buffer
        @pixels.map { |pixel| unpack_color(pixel) }
      end

      def each_packed_pixel(&block)
        return @pixels.each unless block

        @pixels.each(&block)
      end

      def get_pixel(x, y)
        return nil if x < 0 || x >= @width || y < 0 || y >= @height

        unpack_color(@pixels[(y * @width) + x])
      end

      def set_pixel(x, y, color)
        return if x < 0 || x >= @width || y < 0 || y >= @height

        @pixels[(y * @width) + x] = pack_color(color)
      end

      def get_depth(x, y)
        return Float::INFINITY if x < 0 || x >= @width || y < 0 || y >= @height

        @depth_buffer[(y * @width) + x]
      end

      def set_depth(x, y, depth)
        return if x < 0 || x >= @width || y < 0 || y >= @height

        validate_depth!(depth)
        @depth_buffer[(y * @width) + x] = depth
      end

      def write_pixel(x, y, color, depth, depth_test: true, depth_write: true, blend_mode: :none)
        return false if x < 0 || x >= @width || y < 0 || y >= @height
        return false unless depth.is_a?(Numeric) && depth.real? && depth.finite?

        idx = (y * @width) + x
        return false if depth_test && depth >= @depth_buffer[idx]

        @pixels[idx] = case blend_mode
                       when :alpha, :add then blend_pixel(@pixels[idx], color, blend_mode)
                       else pack_color(color)
                       end
        @depth_buffer[idx] = depth if depth_write
        true
      end

      def clear(color: Larb::Color.black, depth: Float::INFINITY)
        validate_depth!(depth)
        @pixels.fill(pack_color(color))
        @depth_buffer.fill(depth)
      end

      # Clears only the part of the area that is inside of the image.
      def clear_area(x:, y:, width:, height:, color: Larb::Color.black, depth: Float::INFINITY)
        validate_depth!(depth)
        pixel = pack_color(color)
        left = [x, 0].max
        length = [x + width, @width].min - left
        return unless length.positive?

        ([y, 0].max...[y + height, @height].min).each do |row|
          @pixels.fill(pixel, (row * @width) + left, length)
          @depth_buffer.fill(depth, (row * @width) + left, length)
        end
      end

      def clear_color(color)
        @pixels.fill(pack_color(color))
      end

      def clear_depth(depth = Float::INFINITY)
        validate_depth!(depth)
        @depth_buffer.fill(depth)
      end

      # Returns a new framebuffer in which each pixel is the average color of `factor` by `factor` pixels. An image that is
      # rendered larger and then downsampled has smooth edges.
      def downsample(factor = 2)
        unless factor.is_a?(Integer) && factor.positive?
          raise ArgumentError, "Downsampling factor must be a positive Integer"
        end
        unless (@width % factor).zero? && (@height % factor).zero?
          raise ArgumentError, "Cannot downsample #{@width}x#{@height} by #{factor}: both sides must be multiples of it"
        end

        width = @width / factor
        height = @height / factor
        pixels = Array.new(width * height) do |index|
          average_block(((index / width) * @width * factor) + (index % width * factor), factor)
        end
        self.class.from_bgra_bytes(width, height, pixels.pack("V*"))
      end

      # Saves the image as PNG, JPEG, BMP, or binary PPM. The extension of the path selects the format.
      def write(path)
        extension = File.extname(path).downcase.sub("jpeg", "jpg")
        unless %w[.png .jpg .bmp .ppm].include?(extension)
          raise ArgumentError, "Cannot save #{path}: use a .png, .jpg, .bmp, or .ppm file name"
        end

        GUI::FileBackend::FrameWriter.build(extension.delete_prefix(".").to_sym, ppm_mode: :binary).write(path.to_s, self)
        self
      end

      def to_ppm
        ppm = String.new(capacity: @width * @height * 12, encoding: Encoding::BINARY)
        ppm << "P3\n#{@width} #{@height}\n255\n"
        @pixels.each_slice(@width) do |row|
          separator = ""
          row.each do |pixel|
            ppm << separator << BYTE_TEXT[(pixel >> 16) & 0xFF] << " " <<
              BYTE_TEXT[(pixel >> 8) & 0xFF] << " " << BYTE_TEXT[pixel & 0xFF]
            separator = " "
          end
          ppm << "\n"
        end
        ppm
      end

      def to_ppm_binary
        ppm = String.new(capacity: (@pixels.length * 3) + 32, encoding: Encoding::BINARY)
        ppm << "P6\n#{@width} #{@height}\n255\n"
        @pixels.each do |pixel|
          ppm << ((pixel >> 16) & 0xFF) << ((pixel >> 8) & 0xFF) << (pixel & 0xFF)
        end
        ppm
      end

      def to_rgba_bytes
        convert_once(:rgba) do |pixels|
          next opaque_rgba_bytes(pixels) if pixels.min >= OPAQUE_BLACK

          pixels.map { |pixel| ((pixel & 0xFFFFFF) << 8) | (pixel >> 24) }.pack("N*")
        end
      end

      def to_bgra_bytes
        convert_once(:bgra) { |pixels| pixels.pack("V*") }
      end

      private

      # A window presents a still picture again and again. Comparing the pixels finds every change, wherever it comes
      # from, and takes at most 2% of the time of a conversion.
      def convert_once(format)
        converted_format, converted_pixels, bytes = @conversion
        return bytes.dup if converted_format == format && converted_pixels == @pixels

        pixels = @pixels.dup
        bytes = yield(pixels)
        @conversion = [format, pixels, bytes].freeze unless frozen?
        bytes.dup
      end

      def average_block(start, size)
        first = @pixels[start]
        opaque = 0xFF000000
        same = true
        red = green = blue = 0
        row = start
        last = start + (size * @width)
        while row < last
          index = row
          row_end = row + size
          while index < row_end
            pixel = @pixels[index]
            opaque &= pixel
            same = false if pixel != first
            red += pixel & 0xFF0000
            green += pixel & 0xFF00
            blue += pixel & 0xFF
            index += 1
          end
          row += @width
        end
        return first > 0xFFFFFF ? first : 0 if same

        count = size * size
        if opaque == 0xFF000000
          half = count / 2
          return pack_bytes(((red >> 16) + half) / count, ((green >> 8) + half) / count, (blue + half) / count, 255)
        end
        average_pixels(Array.new(size) { |y| @pixels[start + (y * @width), size] }.flatten!(1))
      end

      # Colors count by their alpha, so that transparent pixels do not darken the edges next to them.
      def average_pixels(pixels)
        alpha = red = green = blue = 0
        pixels.each do |pixel|
          weight = pixel >> 24
          alpha += weight
          red += red_byte(pixel) * weight
          green += green_byte(pixel) * weight
          blue += blue_byte(pixel) * weight
        end
        return 0 if alpha.zero?

        half = alpha / 2
        pack_bytes((red + half) / alpha, (green + half) / alpha, (blue + half) / alpha,
                   (alpha + (pixels.size / 2)) / pixels.size)
      end

      def validate_depth!(depth)
        return if depth.is_a?(Numeric) && depth.real? && (depth.finite? || depth == Float::INFINITY)

        raise ArgumentError, "Depth must be finite or positive infinity"
      end

      def validate_dimensions!(width, height)
        return if width.is_a?(Integer) && width.positive? && height.is_a?(Integer) && height.positive?

        raise ArgumentError, "Framebuffer dimensions must be positive integers"
      end

      def load_rgba_bytes(buffer)
        bytes = validate_pixel_bytes(buffer)
        if bytes.getbyte(-1) == 255
          # RGBA read one byte earlier is ARGB with the alpha of the pixel before, which is right when all are opaque.
          pixels = [255, bytes].pack("Ca*").unpack("N*")
          return @pixels = pixels if pixels.min >= OPAQUE_BLACK
        end
        @pixels = bytes.unpack("N*").map { |pixel| (pixel >> 8) | ((pixel & 0xFF) << 24) }
      end

      def load_bgra_bytes(buffer)
        @pixels = validate_pixel_bytes(buffer).unpack("V*")
      end

      def validate_pixel_bytes(buffer)
        bytes = String.try_convert(buffer)
        raise ArgumentError, "Pixel buffer must be a String" unless bytes

        expected_size = @width * @height * 4
        unless bytes.bytesize == expected_size
          raise ArgumentError, "Pixel buffer size mismatch: expected #{expected_size}, got #{bytes.bytesize}"
        end

        bytes
      end

      # Big-endian ARGB shifted by one byte reads as RGBA with the next pixel's
      # alpha, which is the right alpha when every pixel is opaque.
      def opaque_rgba_bytes(pixels)
        argb = pixels.pack("N*")
        argb.byteslice(1, argb.bytesize - 1) << 0xFF
      end

      def blend_pixel(destination, source, blend_mode)
        validate_color!(source)
        alpha = source.a
        kept = blend_mode == :add ? 1.0 : 1.0 - alpha
        return blend_transparent_pixel(destination, source, alpha, kept) if destination < OPAQUE_BLACK

        pack_bytes(
          color_byte((source.r * alpha) + ((red_byte(destination) / 255.0) * kept)),
          color_byte((source.g * alpha) + ((green_byte(destination) / 255.0) * kept)),
          color_byte((source.b * alpha) + ((blue_byte(destination) / 255.0) * kept)),
          color_byte(alpha + kept)
        )
      end

      # Pixels store the color itself, not its product with alpha, so both colors count by the part they cover.
      def blend_transparent_pixel(destination, source, alpha, kept)
        kept *= alpha_byte(destination) / 255.0
        covered = alpha + kept
        return destination unless covered.positive?

        scale = 1.0 / [covered, 1.0].min
        pack_bytes(
          color_byte(((source.r * alpha) + ((red_byte(destination) / 255.0) * kept)) * scale),
          color_byte(((source.g * alpha) + ((green_byte(destination) / 255.0) * kept)) * scale),
          color_byte(((source.b * alpha) + ((blue_byte(destination) / 255.0) * kept)) * scale),
          color_byte(covered)
        )
      end

      def pack_color(color)
        validate_color!(color)
        (color_byte(color.a) << 24) | (color_byte(color.r) << 16) | (color_byte(color.g) << 8) | color_byte(color.b)
      end

      def validate_color!(color)
        return if color.is_a?(Larb::Color)

        raise ArgumentError, "Colors must be Larb::Color values"
      end

      def unpack_color(pixel)
        ImmutableColor.new(
          red_byte(pixel) / 255.0,
          green_byte(pixel) / 255.0,
          blue_byte(pixel) / 255.0,
          alpha_byte(pixel) / 255.0
        ).freeze
      end

      def pack_bytes(red, green, blue, alpha)
        (alpha << 24) | (red << 16) | (green << 8) | blue
      end

      def alpha_byte(pixel)
        (pixel >> 24) & 0xFF
      end

      def red_byte(pixel)
        (pixel >> 16) & 0xFF
      end

      def green_byte(pixel)
        (pixel >> 8) & 0xFF
      end

      def blue_byte(pixel)
        pixel & 0xFF
      end

      def color_byte(value)
        return 0 unless value.positive?
        return 255 if value >= 1

        (value * 255).round
      end
    end
  end
end
