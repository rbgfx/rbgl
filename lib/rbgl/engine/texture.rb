# frozen_string_literal: true

module RBGL
  module Engine
    class Texture
      PPM_HEADER = /\A(P[36])(?:\s+|#[^\n]*\n)+(\d+)(?:\s+|#[^\n]*\n)+(\d+)(?:\s+|#[^\n]*\n)+(\d+)\s/m
      WRAP_MODES = %i[repeat clamp mirror].freeze
      FILTER_MODES = %i[nearest linear].freeze

      attr_reader :width, :height, :wrap_s, :wrap_t, :filter_min, :filter_mag

      WRAP_REPEAT = :repeat
      WRAP_CLAMP = :clamp
      WRAP_MIRROR = :mirror

      FILTER_NEAREST = :nearest
      FILTER_LINEAR = :linear

      def initialize(width, height, data = nil)
        unless width.is_a?(Integer) && width.positive? && height.is_a?(Integer) && height.positive?
          raise ArgumentError, "Texture dimensions must be positive integers"
        end

        @width = width
        @height = height
        @data = data ? normalize_data!(data) : Array.new(width * height, immutable_color(Larb::Color.black))
        @levels = [@data]
        @mipmaps_dirty = true
        @wrap_s = WRAP_REPEAT
        @wrap_t = WRAP_REPEAT
        @filter_min = FILTER_LINEAR
        @filter_mag = FILTER_LINEAR
      end

      # The default output would hold every pixel.
      def inspect = "#<#{self.class} #{width}x#{height}>"

      def sample(u, v, lod: 0)
        if lod.to_f.positive?
          level = mip_level_for(lod)
          level_width = width_for_level(level)
          level_height = height_for_level(level)
          filter = @filter_min
        else
          level = 0
          level_width = @width
          level_height = @height
          filter = @filter_mag
        end
        x = finite_coordinate(u) * level_width
        y = finite_coordinate(v) * level_height
        return sample_nearest(level, x, y) if filter == FILTER_NEAREST

        sample_bilinear(level, level_width, level_height, x - 0.5, y - 0.5)
      end

      def data
        @data.dup.freeze
      end

      def get_pixel(x, y)
        pixel_for_level(0, x, y)
      end

      def set_pixel(x, y, color)
        return if x < 0 || x >= @width || y < 0 || y >= @height

        @data[(y.to_i * @width) + x.to_i] = immutable_color(color)
        @mipmaps_dirty = true
      end

      def generate_mipmaps!
        rebuild_mipmap_chain!
        self
      end

      def wrap_s=(mode)
        @wrap_s = validate_wrap_mode!(mode)
      end

      def wrap_t=(mode)
        @wrap_t = validate_wrap_mode!(mode)
      end

      def filter_min=(filter)
        @filter_min = validate_filter_mode!(filter)
      end

      def filter_mag=(filter)
        @filter_mag = validate_filter_mode!(filter)
      end

      def self.from_ppm(filename)
        content = File.binread(filename)
        format, width, height, max_val, body_offset = parse_ppm_header(content)
        samples = parse_ppm_samples(content, format, width * height, max_val, body_offset)

        new(width, height, colors_from_ppm_samples(samples, max_val))
      end

      # Reads PNG, JPEG, BMP, and PPM files.
      def self.from_image(filename)
        begin
          require "tessel"
        rescue LoadError
          raise ArgumentError, "Texture.from_image requires the tessel gem"
        end

        image = Tessel.read(filename)
        # Phones store many photos sideways.
        image = image.upright if image.respond_to?(:upright)
        from_rgba_bytes(image.width, image.height, image.to_rgba_bytes)
      end

      def self.from_png(filename) = from_image(filename)

      def self.from_rgba_bytes(width, height, bytes)
        buffer = String.try_convert(bytes)
        raise ArgumentError, "Texture bytes must be a String" unless buffer
        unless (buffer.bytesize % 4).zero?
          raise ArgumentError, "RGBA texture bytes must have 4 bytes per pixel"
        end

        colors = Hash.new do |cache, pixel|
          cache[pixel] = ImmutableColor.new(
            (pixel >> 24) / 255.0, ((pixel >> 16) & 0xFF) / 255.0, ((pixel >> 8) & 0xFF) / 255.0, (pixel & 0xFF) / 255.0
          ).freeze
        end
        new(width, height, buffer.unpack("N*").map { |pixel| colors[pixel] })
      end

      def self.checker(width, height, size, color1 = Larb::Color.white, color2 = Larb::Color.black)
        data = Array.new(width * height)
        height.times do |y|
          width.times do |x|
            checker = ((x / size) + (y / size)) % 2
            data[(y * width) + x] = checker == 0 ? color1 : color2
          end
        end
        new(width, height, data)
      end

      def self.solid(width, height, color)
        immutable = ImmutableColor.from(color)
        new(width, height, Array.new(width * height, immutable))
      end

      def self.parse_ppm_header(content)
        match = PPM_HEADER.match(content)
        raise ArgumentError, "Invalid PPM header" unless match

        format = match[1]
        width = match[2].to_i
        height = match[3].to_i
        max_val = match[4].to_i
        raise ArgumentError, "Unsupported PPM max value: #{max_val}" unless max_val.between?(1, 65_535)

        [format, width, height, max_val, match.end(0)]
      end

      def self.parse_ppm_samples(content, format, pixel_count, max_val, body_offset)
        case format
        when "P3"
          parse_p3_samples(content.byteslice(body_offset..), pixel_count, max_val)
        when "P6"
          parse_p6_samples(content, body_offset, pixel_count, max_val)
        else
          raise ArgumentError, "Unsupported PPM format: #{format}"
        end
      end

      def self.parse_p3_samples(body, pixel_count, max_val)
        tokens = body.to_s.gsub(/#[^\n]*/, " ").split
        expected_count = pixel_count * 3
        raise ArgumentError, "PPM pixel data is truncated" if tokens.length < expected_count

        tokens.first(expected_count).map do |token|
          raise ArgumentError, "Invalid PPM sample: #{token}" unless /\A\d+\z/.match?(token)

          value = token.to_i
          raise ArgumentError, "PPM sample exceeds max value: #{value}" if value > max_val

          value
        end
      end

      def self.parse_p6_samples(content, body_offset, pixel_count, max_val)
        sample_size = max_val < 256 ? 1 : 2
        expected_bytes = pixel_count * 3 * sample_size
        body = content.byteslice(body_offset, expected_bytes)
        raise ArgumentError, "PPM pixel data is truncated" unless body && body.bytesize == expected_bytes

        samples = body.unpack(sample_size == 1 ? "C*" : "n*")
        excessive = samples.find { |sample| sample > max_val }
        raise ArgumentError, "PPM sample exceeds max value: #{excessive}" if excessive

        samples
      end

      def self.colors_from_ppm_samples(samples, max_val)
        samples.each_slice(3).map do |r, g, b|
          Larb::Color.rgb(r / max_val.to_f, g / max_val.to_f, b / max_val.to_f)
        end
      end

      private_class_method :parse_ppm_header, :parse_ppm_samples, :parse_p3_samples,
                           :parse_p6_samples, :colors_from_ppm_samples

      private

      def normalize_data!(data)
        raise ArgumentError, "Texture data must be convertible to an Array" unless data.respond_to?(:to_a)

        normalized = data.to_a
        expected_size = @width * @height

        unless normalized.size == expected_size
          raise ArgumentError, "Texture data size mismatch: expected #{expected_size}, got #{normalized.size}"
        end

        return normalized.dup if normalized.all?(ImmutableColor)

        normalized.map { |pixel| immutable_color(pixel) }
      end

      def validate_color!(color)
        return color if color.is_a?(Larb::Color)

        raise ArgumentError, "Texture data must contain only Larb::Color values"
      end

      def immutable_color(color)
        ImmutableColor.from(validate_color!(color))
      end

      def validate_wrap_mode!(mode)
        normalized = mode.to_sym
        return normalized if WRAP_MODES.include?(normalized)

        raise ArgumentError, "Unsupported wrap mode: #{mode}"
      end

      def validate_filter_mode!(mode)
        normalized = mode.to_sym
        return normalized if FILTER_MODES.include?(normalized)

        raise ArgumentError, "Unsupported filter mode: #{mode}"
      end

      def finite_coordinate(value)
        coordinate = value.to_f
        coordinate.finite? ? coordinate : 0.0
      end

      def sample_nearest(level, x, y)
        pixel_for_level(level, x.floor, y.floor, wrap_s: @wrap_s, wrap_t: @wrap_t)
      end

      def sample_bilinear(level, level_width, level_height, x, y)
        x0 = x.floor
        y0 = y.floor
        fx = x - x0
        fy = y - y0

        texels = level.zero? ? @data : level_data(level)
        column0 = wrap_index(x0, level_width, @wrap_s)
        column1 = wrap_index(x0 + 1, level_width, @wrap_s)
        row0 = wrap_index(y0, level_height, @wrap_t) * level_width
        row1 = wrap_index(y0 + 1, level_height, @wrap_t) * level_width

        c00 = texels[row0 + column0]
        c10 = texels[row0 + column1]
        c01 = texels[row1 + column0]
        c11 = texels[row1 + column1]

        c0 = c00.lerp(c10, fx)
        c1 = c01.lerp(c11, fx)
        c0.lerp(c1, fy)
      end

      def mip_level_for(lod)
        return 0 unless lod.to_f.positive?

        rebuild_mipmap_chain! if @mipmaps_dirty
        [lod, @levels.size - 1].min.floor
      end

      def pixel_for_level(level, x, y, wrap_s: WRAP_CLAMP, wrap_t: WRAP_CLAMP)
        level_width = width_for_level(level)
        level_height = height_for_level(level)
        level_data = level.zero? ? @data : level_data(level)
        sample_x = wrap_index(x.to_i, level_width, wrap_s)
        sample_y = wrap_index(y.to_i, level_height, wrap_t)
        level_data[(sample_y * level_width) + sample_x]
      end

      def wrap_index(index, size, mode)
        case mode
        when WRAP_REPEAT
          index % size
        when WRAP_CLAMP
          index.clamp(0, size - 1)
        when WRAP_MIRROR
          mirrored = index % (size * 2)
          mirrored < size ? mirrored : ((size * 2) - mirrored - 1)
        end
      end

      def level_data(level)
        rebuild_mipmap_chain! if @mipmaps_dirty
        @levels[level] || @data
      end

      def width_for_level(level)
        [@width >> level, 1].max
      end

      def height_for_level(level)
        [@height >> level, 1].max
      end

      def rebuild_mipmap_chain!
        @levels = [@data]

        current_data = @data
        current_width = @width
        current_height = @height

        while current_width > 1 || current_height > 1
          next_width = [current_width / 2, 1].max
          next_height = [current_height / 2, 1].max
          current_data = build_next_level(current_data, current_width, current_height, next_width, next_height)
          @levels << current_data
          current_width = next_width
          current_height = next_height
        end

        @mipmaps_dirty = false
      end

      def build_next_level(source_data, source_width, source_height, target_width, target_height)
        Array.new(target_width * target_height) do |index|
          x = index % target_width
          y = index / target_width
          start_x = x * source_width.fdiv(target_width)
          end_x = x == target_width - 1 ? source_width.to_f : (x + 1) * source_width.fdiv(target_width)
          start_y = y * source_height.fdiv(target_height)
          end_y = y == target_height - 1 ? source_height.to_f : (y + 1) * source_height.fdiv(target_height)
          average_texel_area(source_data, source_width, start_x, end_x, start_y, end_y)
        end
      end

      def average_texel_area(source_data, source_width, start_x, end_x, start_y, end_y)
        red = green = blue = alpha = total_weight = 0.0

        (start_y.floor...end_y.ceil).each do |y|
          y_weight = [end_y, y + 1].min - [start_y, y].max
          (start_x.floor...end_x.ceil).each do |x|
            weight = ([end_x, x + 1].min - [start_x, x].max) * y_weight
            color = source_data[(y * source_width) + x]
            red += color.r * weight
            green += color.g * weight
            blue += color.b * weight
            alpha += color.a * weight
            total_weight += weight
          end
        end

        immutable_color(Larb::Color.new(
          red / total_weight,
          green / total_weight,
          blue / total_weight,
          alpha / total_weight
        ))
      end
    end
  end
end
