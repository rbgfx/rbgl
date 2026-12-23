# frozen_string_literal: true

module RBGL
  module GUI
    class FileBackend < Backend
      class BmpWriter < FrameWriter
        def extension
          "bmp"
        end

        def write(filename, framebuffer)
          File.binwrite(filename, encode(framebuffer))
        end

        private

        def encode(framebuffer)
          width = framebuffer.width
          height = framebuffer.height
          row_size = (((24 * width) + 31) / 32) * 4
          pixel_data_size = row_size * height
          file_size = 54 + pixel_data_size

          header = [
            0x42, 0x4D,
            file_size,
            0, 0,
            54
          ].pack("CCVvvV")

          dib = [
            40,
            width, height,
            1,
            24,
            0,
            pixel_data_size,
            2835, 2835,
            0, 0
          ].pack("VVVvvVVVVVV")

          header + dib + pixel_rows(framebuffer, width, height, row_size)
        end

        def pixel_rows(framebuffer, width, height, row_size)
          padding = "\x00" * (row_size - (width * 3))
          pixels = String.new(capacity: row_size * height, encoding: Encoding::BINARY)

          framebuffer.each_packed_pixel.each_slice(width).reverse_each do |row|
            row.each do |pixel|
              pixels << (pixel & 0xFF) << ((pixel >> 8) & 0xFF) << ((pixel >> 16) & 0xFF)
            end
            pixels << padding
          end

          pixels
        end
      end
    end
  end
end
