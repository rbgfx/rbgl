# frozen_string_literal: true

require "delegate"
require_relative "event"
require_relative "picture_scaler"

module RBGL
  module GUI
    # A backend whose program draws and points in pictures of one size, whatever the size of the window is.
    class FixedResolution < SimpleDelegator
      # A framebuffer at the size of the window. Backends for screens read only bytes, which takes less time than
      # building all of it.
      class ScaledPicture < Delegator
        attr_reader :width, :height

        def initialize(framebuffer, width, height, scaler)
          super(framebuffer)
          @width = width
          @height = height
          @scaler = scaler
        end

        def to_rgba_bytes
          scale(@source.to_rgba_bytes)
        end

        def to_bgra_bytes
          scale(@source.to_bgra_bytes)
        end

        def __getobj__
          @scaled ||= Engine::Framebuffer.from_bgra_bytes(@width, @height, to_bgra_bytes)
        end

        def __setobj__(framebuffer)
          @source = framebuffer
        end

        private

        def scale(bytes)
          source_size = [@source.width, @source.height]
          viewport = PictureScaler.viewport(*source_size, @width, @height)
          @scaler.scale(bytes, *source_size, @width, @height, viewport)
        end
      end
      private_constant :ScaledPicture

      def initialize(backend, width, height)
        super(backend)
        @resolution = [width, height].freeze
        @scaler = PictureScaler.new
      end

      def present(framebuffer)
        size = __getobj__.framebuffer_size
        framebuffer = ScaledPicture.new(framebuffer, *size, @scaler) unless size == [framebuffer.width, framebuffer.height]
        __getobj__.present(framebuffer)
      end

      def set_pixels(buffer, width, height)
        return __getobj__.set_pixels(buffer, width, height) if __getobj__.framebuffer_size == [width, height]

        present(Engine::Framebuffer.from_rgba_bytes(width, height, buffer))
      end

      def poll_events
        Array(__getobj__.poll_events).filter_map { |event| event.is_a?(Event) ? convert_event(event) : event }
      end

      def poll_events_raw
        poll_events.map(&:to_h)
      end

      private

      # The program keeps its resolution, so only the backend has to know the new size of the window.
      def convert_event(event)
        if event.type == :resize
          __getobj__.resize(event.width, event.height)
          return
        end
        size = [__getobj__.width, __getobj__.height]
        return event if size == @resolution || !(event[:x] && event[:y])

        left, top, width, height = PictureScaler.viewport(*@resolution, *size)
        x_scale = @resolution[0].fdiv(width)
        y_scale = @resolution[1].fdiv(height)
        movement = event[:dx] && event[:dy] ? { dx: event[:dx] * x_scale, dy: event[:dy] * y_scale } : {}
        position = { x: (event[:x] - left) * x_scale, y: (event[:y] - top) * y_scale }
        Event.new(event.type, **event.data, **position, **movement)
      end
    end
  end
end
