# frozen_string_literal: true

require_relative "key_mapper"

module RBGL
  module GUI
    module Cocoa
      METACO_AVAILABLE = begin
        require "metaco"
        true
      rescue LoadError
        false
      end

      class Backend < GUI::Backend
        BUTTON_NAMES = { 0 => :left, 1 => :right, 2 => :middle }.freeze

        def initialize(width, height, title = "RBGL", env: ENV, resizable: false, high_dpi: false, **_options)
          @env = env
          unless METACO_AVAILABLE
            raise LoadError, "metaco gem is required for Cocoa backend. Install it with: gem install metaco"
          end

          super(width, height, title)
          Metaco.init
          @handle = Metaco.window_create(width, height, title, resizable: resizable, high_dpi: high_dpi)
          @framebuffer_width, @framebuffer_height = Metaco.framebuffer_size(@handle)
        end

        def present(framebuffer)
          return false unless @handle

          bytes = framebuffer.to_rgba_bytes
          width = @framebuffer_width
          height = @framebuffer_height
          bytes = scale_pixels(bytes, framebuffer.width, framebuffer.height, width, height) if [width, height] != [framebuffer.width, framebuffer.height]
          Metaco.set_pixels(@handle, bytes, width, height)
          Metaco.present(@handle)
          true
        end

        def poll_events
          return [] unless @handle

          raw_events = [*@waited_events, *Metaco.poll_events(@handle)]
          @waited_events = nil
          raw_events.filter_map { |event| convert_event(event) }
        end

        def wait_events(timeout = nil)
          return true unless @handle
          # Metaco 0.3.0 and older take only the window and return after 1 ms.
          return super if Metaco.method(:poll_events).arity == 1

          wait_until(timeout) do |remaining|
            @waited_events = [*@waited_events, *Metaco.poll_events(@handle, timeout: remaining)]
            @waited_events.any? || should_close?
          end
        end

        def should_close?
          return true unless @handle

          Metaco.should_close?(@handle)
        end

        def close
          return unless @handle

          Metaco.window_destroy(@handle)
          @handle = nil
        end

        def set_pixels(buffer, width, height)
          return unless @handle

          bytes = validate_rgba_buffer(buffer, width, height)
          bytes = scale_pixels(bytes, width, height, @framebuffer_width, @framebuffer_height) if [width, height] != [@framebuffer_width, @framebuffer_height]
          Metaco.set_pixels(@handle, bytes, @framebuffer_width, @framebuffer_height)
          Metaco.present(@handle)
        end

        def resize(width, height)
          super
          @framebuffer_width, @framebuffer_height = Metaco.framebuffer_size(@handle)
        end

        def fullscreen=(value)
          return unless @handle

          require_metaco_method(:window_set_fullscreen, "Full screen")
          Metaco.window_set_fullscreen(@handle, value)
          @framebuffer_width, @framebuffer_height = Metaco.framebuffer_size(@handle)
        end

        def fullscreen?
          return false unless @handle && Metaco.respond_to?(:window_fullscreen?)

          Metaco.window_fullscreen?(@handle)
        end

        def cursor_visible=(value)
          return unless @handle

          require_metaco_method(:window_set_cursor_visible, "Hiding the cursor")
          Metaco.window_set_cursor_visible(@handle, value)
        end

        def mouse_capture_available?
          Metaco.respond_to?(:window_set_mouse_captured)
        end

        def mouse_captured=(value)
          return unless @handle

          require_metaco_method(:window_set_mouse_captured, "Capturing the mouse", newer_than: "0.4.0")
          Metaco.window_set_mouse_captured(@handle, value)
        end

        def clipboard_available?
          Metaco.respond_to?(:clipboard_text)
        end

        def clipboard_text
          require_metaco_method(:clipboard_text, "The clipboard", newer_than: "0.4.0")
          Metaco.clipboard_text
        end

        def clipboard_text=(text)
          require_metaco_method(:clipboard_text=, "The clipboard", newer_than: "0.4.0")
          Metaco.clipboard_text = text
        end

        def metal_available?
          return false unless @handle

          Metaco.metal_compute_available?(@handle)
        end

        def native_handle
          @handle
        end

        private

        def require_metaco_method(name, feature, newer_than: "0.3.0")
          return if Metaco.respond_to?(name)

          raise BackendUnavailable, "#{feature} requires a metaco version newer than #{newer_than}"
        end

        def convert_event(raw)
          type = raw[:type]

          case type
          when :key_press
            Event.new(:key_press, key: normalize_key(raw[:key], raw[:char]), keycode: raw[:key], char: raw[:char], modifiers: raw[:modifiers] || [])
          when :key_release
            Event.new(:key_release, key: normalize_key(raw[:key]), keycode: raw[:key], modifiers: raw[:modifiers] || [])
          when :mouse_press
            Event.new(:mouse_press, x: raw[:x], y: mouse_y(raw[:y]), button: raw[:button], button_name: BUTTON_NAMES[raw[:button]], modifiers: raw[:modifiers] || [])
          when :mouse_release
            Event.new(:mouse_release, x: raw[:x], y: mouse_y(raw[:y]), button: raw[:button], button_name: BUTTON_NAMES[raw[:button]], modifiers: raw[:modifiers] || [])
          when :mouse_move
            # Metaco counts y and dy upward. Version 0.4.0 and older have no dx and dy.
            movement = raw[:dx] ? { dx: raw[:dx], dy: 0 - raw[:dy] } : {}
            Event.new(:mouse_move, x: raw[:x], y: mouse_y(raw[:y]), **movement, modifiers: raw[:modifiers] || [])
          when :scroll
            Event.new(:scroll, dx: raw[:dx], dy: raw[:dy], modifiers: raw[:modifiers] || [])
          when :focus, :blur
            Event.new(type)
          when :resize
            Event.new(:resize, width: raw[:width], height: raw[:height],
                               framebuffer_width: raw[:framebuffer_width], framebuffer_height: raw[:framebuffer_height])
          else
            nil
          end
        end

        def normalize_key(key, char = nil)
          KeyMapper.key(key, char)
        end

        def mouse_y(y)
          @height ? @height - 1 - y : y
        end

        # Scaling costs more than the conversion, so a still picture reuses it as well.
        def scale_pixels(bytes, *dimensions)
          source, source_dimensions, scaled = @scaling
          return scaled if source_dimensions == dimensions && source == bytes

          scaled = scale_rows(bytes, *dimensions).freeze
          @scaling = [bytes.dup, dimensions, scaled].freeze
          scaled
        end

        def scale_rows(bytes, source_width, source_height, target_width, target_height)
          columns = Array.new(target_width) { |x| x * source_width / target_width }
          scaled = String.new(capacity: target_width * target_height * 4, encoding: Encoding::BINARY)
          row = nil
          row_y = nil
          target_height.times do |y|
            source_y = y * source_height / target_height
            unless source_y == row_y
              pixels = bytes.unpack("@#{source_y * source_width * 4}L#{source_width}")
              row = pixels.values_at(*columns).pack("L*")
              row_y = source_y
            end
            scaled << row
          end
          scaled
        end
      end
    end
  end
end
