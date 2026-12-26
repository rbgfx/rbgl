# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"

class TextureTest < Test::Unit::TestCase
  setup do
    @tex = RBGL::Engine::Texture.new(4, 4)
  end

  test "initializes with width and height" do
    assert_equal 4, @tex.width
    assert_equal 4, @tex.height
  end

  test "data is initialized with black" do
    assert_equal 16, @tex.data.size
    assert_kind_of Larb::Color, @tex.data[0]
  end

  test "data does not expose the mutable pixel array" do
    pixels = @tex.data

    assert_raise(FrozenError) { pixels[0] = Larb::Color.red }
    assert_equal Larb::Color.black.to_a, @tex.get_pixel(0, 0).to_a
  end

  test "default wrap modes are repeat" do
    assert_equal :repeat, @tex.wrap_s
    assert_equal :repeat, @tex.wrap_t
  end

  test "default filter modes are linear" do
    assert_equal :linear, @tex.filter_min
    assert_equal :linear, @tex.filter_mag
  end

  test "initialization rejects data with unexpected size" do
    assert_raise(ArgumentError) do
      RBGL::Engine::Texture.new(2, 2, [Larb::Color.black])
    end
  end

  test "initialization rejects data with unsupported pixel types" do
    bad_pixels = Array.new(4, :red)

    assert_raise(ArgumentError) do
      RBGL::Engine::Texture.new(2, 2, bad_pixels)
    end
  end

  test "initialization rejects non enumerable data" do
    assert_raise(ArgumentError) do
      RBGL::Engine::Texture.new(2, 2, 123)
    end
  end

  test "get_pixel returns pixel at position" do
    color = @tex.get_pixel(0, 0)
    assert_kind_of Larb::Color, color
  end

  test "get_pixel clamps out of bounds" do
    color = @tex.get_pixel(-1, -1)
    assert_kind_of Larb::Color, color
    color = @tex.get_pixel(100, 100)
    assert_kind_of Larb::Color, color
  end

  test "set_pixel sets pixel at position" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @tex.set_pixel(2, 2, red)
    assert_equal red.to_a, @tex.get_pixel(2, 2).to_a
  end

  test "set_pixel rejects unsupported pixel types" do
    assert_raise(ArgumentError) do
      @tex.set_pixel(1, 1, :red)
    end
  end

  test "set_pixel ignores out of bounds" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @tex.set_pixel(-1, 0, red)
    @tex.set_pixel(0, -1, red)
    @tex.set_pixel(4, 0, red)
    @tex.set_pixel(0, 4, red)
  end

  test "sample returns color at UV" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    @tex.set_pixel(0, 0, red)
    @tex.filter_mag = :nearest

    color = @tex.sample(0.0, 0.0)
    assert_kind_of Larb::Color, color
  end

  test "sample with repeat wrap" do
    @tex.wrap_s = :repeat
    color = @tex.sample(1.5, 0.5)
    assert_kind_of Larb::Color, color
  end

  test "sample with clamp wrap" do
    @tex.wrap_s = :clamp
    color = @tex.sample(1.5, 0.5)
    assert_kind_of Larb::Color, color
  end

  test "sample with mirror wrap" do
    @tex.wrap_s = :mirror
    color = @tex.sample(1.5, 0.5)
    assert_kind_of Larb::Color, color
  end

  test "sample with nearest filter" do
    @tex.filter_mag = :nearest
    color = @tex.sample(0.25, 0.25)
    assert_kind_of Larb::Color, color
  end

  test "nearest repeat sampling starts at the first texel" do
    tex = RBGL::Engine::Texture.new(2, 1, [Larb::Color.red, Larb::Color.blue])
    tex.wrap_s = :repeat
    tex.filter_mag = :nearest

    assert_equal Larb::Color.red.to_a, tex.sample(0.0, 0.5).to_a
    assert_equal Larb::Color.red.to_a, tex.sample(1.0, 0.5).to_a
  end

  test "sample with linear filter" do
    @tex.filter_mag = :linear
    color = @tex.sample(0.25, 0.25)
    assert_kind_of Larb::Color, color
  end

  test "linear repeat filtering interpolates across the seam" do
    tex = RBGL::Engine::Texture.new(2, 1, [Larb::Color.red, Larb::Color.blue])
    tex.wrap_s = :repeat
    tex.filter_mag = :linear

    left = tex.sample(-1e-6, 0.5)
    right = tex.sample(1e-6, 0.5)

    assert_in_delta left.r, right.r, 1e-4
    assert_in_delta left.b, right.b, 1e-4
  end

  test "wrap setters reject unsupported modes" do
    assert_raise(ArgumentError) { @tex.wrap_s = :invalid }
    assert_raise(ArgumentError) { @tex.wrap_t = :invalid }
  end

  test "filter setters reject unsupported modes" do
    assert_raise(ArgumentError) { @tex.filter_min = :invalid }
    assert_raise(ArgumentError) { @tex.filter_mag = :invalid }
  end

  test "sample uses magnification filter when lod is zero" do
    tex = RBGL::Engine::Texture.new(2, 2)
    tex.set_pixel(0, 0, Larb::Color.rgb(1.0, 0.0, 0.0))
    tex.set_pixel(1, 0, Larb::Color.rgb(0.0, 1.0, 0.0))
    tex.set_pixel(0, 1, Larb::Color.rgb(0.0, 0.0, 1.0))
    tex.set_pixel(1, 1, Larb::Color.rgb(1.0, 1.0, 1.0))
    tex.filter_mag = :nearest
    tex.filter_min = :linear

    color = tex.sample(0.5, 0.5, lod: 0)

    assert_in_delta 1.0, color.r, 0.001
    assert_in_delta 1.0, color.g, 0.001
    assert_in_delta 1.0, color.b, 0.001
  end

  test "sample uses minification filter when lod is positive" do
    tex = RBGL::Engine::Texture.new(2, 2)
    tex.set_pixel(0, 0, Larb::Color.rgb(1.0, 0.0, 0.0))
    tex.set_pixel(1, 0, Larb::Color.rgb(0.0, 1.0, 0.0))
    tex.set_pixel(0, 1, Larb::Color.rgb(0.0, 0.0, 1.0))
    tex.set_pixel(1, 1, Larb::Color.rgb(1.0, 1.0, 1.0))
    tex.filter_mag = :nearest
    tex.filter_min = :linear

    color = tex.sample(0.5, 0.5, lod: 1)

    assert_in_delta 0.5, color.r, 0.001
    assert_in_delta 0.5, color.g, 0.001
    assert_in_delta 0.5, color.b, 0.001
  end

  test "positive lod samples generated mip levels" do
    tex = RBGL::Engine::Texture.new(4, 4)
    white = Larb::Color.rgb(1.0, 1.0, 1.0)
    black = Larb::Color.rgb(0.0, 0.0, 0.0)

    4.times do |y|
      4.times do |x|
        tex.set_pixel(x, y, (x + y).even? ? white : black)
      end
    end

    tex.filter_min = :nearest

    color = tex.sample(0.125, 0.125, lod: 1)

    assert_in_delta 0.5, color.r, 0.001
    assert_in_delta 0.5, color.g, 0.001
    assert_in_delta 0.5, color.b, 0.001
  end

  test "mipmaps include the full source area for odd dimensions" do
    tex = RBGL::Engine::Texture.new(3, 1, [Larb::Color.black, Larb::Color.black, Larb::Color.red])

    color = tex.sample(0.5, 0.5, lod: 1)

    assert_in_delta 1.0 / 3.0, color.r, 1e-10
  end

  test "mipmap area bounds do not exceed odd source dimensions" do
    tex = RBGL::Engine::Texture.solid(27, 29, Larb::Color.red)

    tex.generate_mipmaps!
    color = tex.sample(0.5, 0.5, lod: 100)

    assert_equal Larb::Color.red.to_a, color.to_a
  end

  test "checker creates checkerboard texture" do
    tex = RBGL::Engine::Texture.checker(8, 8, 2)
    assert_equal 8, tex.width
    assert_equal 8, tex.height
  end

  test "solid creates solid color texture" do
    red = Larb::Color.new(1.0, 0.0, 0.0, 1.0)
    tex = RBGL::Engine::Texture.solid(4, 4, red)
    assert_equal red.to_a, tex.get_pixel(2, 2).to_a
  end

  test "solid safely shares immutable color objects" do
    red = Larb::Color.red
    tex = RBGL::Engine::Texture.solid(2, 1, red)

    assert_raise(FrozenError) { tex.get_pixel(0, 0).r = 0.25 }
    red.g = 0.5

    assert_same tex.get_pixel(0, 0), tex.get_pixel(1, 0)
    assert_in_delta 1.0, tex.get_pixel(1, 0).r, 0.001
    assert_in_delta 0.0, tex.get_pixel(1, 0).g, 0.001
  end

  test "set_pixel does not retain caller-owned colors" do
    red = Larb::Color.red
    @tex.set_pixel(0, 0, red)

    red.r = 0.25

    assert_in_delta 1.0, @tex.get_pixel(0, 0).r, 0.001
  end

  test "WRAP constants are defined" do
    assert_equal :repeat, RBGL::Engine::Texture::WRAP_REPEAT
    assert_equal :clamp, RBGL::Engine::Texture::WRAP_CLAMP
    assert_equal :mirror, RBGL::Engine::Texture::WRAP_MIRROR
  end

  test "FILTER constants are defined" do
    assert_equal :nearest, RBGL::Engine::Texture::FILTER_NEAREST
    assert_equal :linear, RBGL::Engine::Texture::FILTER_LINEAR
  end

  test "from_rgba_bytes keeps top-down order and alpha" do
    tex = RBGL::Engine::Texture.from_rgba_bytes(1, 2, [255, 0, 51, 255, 0, 102, 0, 0].pack("C*"))

    assert_equal [1.0, 0.0, 0.2, 1.0], tex.get_pixel(0, 0).to_a.map { |value| value.round(6) }
    assert_equal [0.0, 0.4, 0.0, 0.0], tex.get_pixel(0, 1).to_a.map { |value| value.round(6) }
  end

  test "from_rgba_bytes rejects buffers that do not match the dimensions" do
    assert_raise(ArgumentError) { RBGL::Engine::Texture.from_rgba_bytes(1, 1, [255, 0, 0, 255]) }
    assert_raise(ArgumentError) { RBGL::Engine::Texture.from_rgba_bytes(1, 1, "\0" * 5) }
    assert_raise(ArgumentError) { RBGL::Engine::Texture.from_rgba_bytes(2, 1, "\0" * 4) }
    assert_raise(ArgumentError) { RBGL::Engine::Texture.from_rgba_bytes(0, 1, "") }
  end

  test "from_image loads PNG file" do
    begin
      require "tessel"
    rescue LoadError
      omit("tessel gem is not installed")
    end

    Dir.mktmpdir do |tmpdir|
      png_file = File.join(tmpdir, "test.png")
      pixels = [255, 0, 0, 255, 0, 0, 255, 128].pack("C*")
      Tessel::Image.from_rgba(2, 1, pixels).write(png_file)

      tex = RBGL::Engine::Texture.from_image(png_file)
      assert_equal tex.data.map(&:to_a), RBGL::Engine::Texture.from_png(png_file).data.map(&:to_a)

      assert_equal [2, 1], [tex.width, tex.height]
      assert_equal [1.0, 0.0, 0.0, 1.0], tex.get_pixel(0, 0).to_a
      assert_in_delta 128 / 255.0, tex.get_pixel(1, 0).a, 0.0001
    end
  end

  test "from_image turns a photo upright" do
    begin
      require "tessel"
    rescue LoadError
      omit("tessel gem is not installed")
    end
    omit("needs Tessel 0.4") unless Tessel::Image.method_defined?(:upright)

    Dir.mktmpdir do |directory|
      # A red and a blue pixel side by side, which the Exif data turns by 90 degrees.
      png = Tessel::PNG.encode(Tessel::Image.from_rgba(2, 1, [255, 0, 0, 255, 0, 0, 255, 255].pack("C*")))
      exif = "MM\0*".b + [8, 1, 0x112, 3, 1, 6, 0].pack("NnnnNnn")
      chunk = [exif.bytesize].pack("N") + "eXIf" + exif + [Zlib.crc32("eXIf".b + exif)].pack("N")
      path = File.join(directory, "photo.png")
      File.binwrite(path, png.byteslice(0, 33) + chunk + png.byteslice(33..))

      tex = RBGL::Engine::Texture.from_image(path)
      assert_equal [1, 2], [tex.width, tex.height]
      assert_equal [1.0, 0.0, 0.0, 1.0], tex.get_pixel(0, 0).to_a
    end
  end

  test "from_ppm loads PPM file" do
    Dir.mktmpdir do |tmpdir|
      ppm_file = File.join(tmpdir, "test.ppm")
      ppm_content = <<~PPM
        P3
        # comment
        2 2
        255
        255 0 0
        0 255 0
        0 0 255
        255 255 255
      PPM
      File.write(ppm_file, ppm_content)

      tex = RBGL::Engine::Texture.from_ppm(ppm_file)
      assert_equal 2, tex.width
      assert_equal 2, tex.height
      assert_equal 4, tex.data.size

      # Check pixel colors
      red_pixel = tex.get_pixel(0, 0)
      assert_in_delta 1.0, red_pixel.r, 0.01
      assert_in_delta 0.0, red_pixel.g, 0.01
      assert_in_delta 0.0, red_pixel.b, 0.01
    end
  end

  test "from_ppm loads binary P6 files" do
    Dir.mktmpdir do |tmpdir|
      ppm_file = File.join(tmpdir, "test_binary.ppm")
      header = "P6\n2 2\n255\n"
      pixels = [
        255, 0, 0,
        0, 255, 0,
        0, 0, 255,
        255, 255, 255
      ].pack("C*")
      File.binwrite(ppm_file, header + pixels)

      tex = RBGL::Engine::Texture.from_ppm(ppm_file)

      assert_equal 2, tex.width
      assert_equal 2, tex.height
      assert_equal 4, tex.data.size

      green_pixel = tex.get_pixel(1, 0)
      assert_in_delta 0.0, green_pixel.r, 0.01
      assert_in_delta 1.0, green_pixel.g, 0.01
      assert_in_delta 0.0, green_pixel.b, 0.01
    end
  end

  test "from_ppm rejects max values above 65535" do
    Dir.mktmpdir do |tmpdir|
      ppm_file = File.join(tmpdir, "bad.ppm")
      ppm_content = <<~PPM
        P3
        1 1
        70000
        0 0 0
      PPM
      File.write(ppm_file, ppm_content)

      assert_raise(ArgumentError) do
        RBGL::Engine::Texture.from_ppm(ppm_file)
      end
    end
  end

  test "from_ppm rejects malformed and out-of-range P3 samples" do
    ["-1 0 0", "1.5 2 3", "garbage 255 0 0", "256 0 0"].each do |body|
      assert_raise(ArgumentError) do
        RBGL::Engine::Texture.send(:parse_p3_samples, body, 1, 255)
      end
    end
  end

  test "from_ppm rejects out-of-range P6 samples and empty images" do
    Dir.mktmpdir do |tmpdir|
      { "P6\n1 1\n100\n\x64\x65\x00" => /exceeds max value: 101/,
        "P6\n1 1\n256\n\x01\x00\x01\x01\x00\x00" => /exceeds max value: 257/,
        "P6\n0 0\n255\n" => /positive integers/,
        "P3\n0 5\n255\n" => /positive integers/ }.each do |content, message|
        path = File.join(tmpdir, "bad.ppm")
        File.binwrite(path, content)

        assert_raise_message(message) { RBGL::Engine::Texture.from_ppm(path) }
      end
    end
  end

  test "rejects dimensions that are not positive integers" do
    [[0, 1], [1, 0], [-2, -2], [2.5, 2], [nil, 2]].each do |width, height|
      assert_raise(ArgumentError) { RBGL::Engine::Texture.new(width, height) }
    end
  end

  test "sample tolerates non-finite coordinates and level of detail" do
    texture = RBGL::Engine::Texture.solid(2, 2, Larb::Color.red)

    [Float::NAN, Float::INFINITY, -Float::INFINITY].each do |value|
      assert_equal Larb::Color.red.to_a, texture.sample(value, 0.5).to_a
      assert_equal Larb::Color.red.to_a, texture.sample(0.5, value).to_a
      assert_equal Larb::Color.red.to_a, texture.sample(0.5, 0.5, lod: value).to_a
    end
  end
end
