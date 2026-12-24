# frozen_string_literal: true

module RBGL
  module GUI
    class BackendUnavailable < StandardError
    end

    class BackendSelectionError < ArgumentError
    end

    class Backend
      # The pause of a backend that cannot wait for events, which is one frame at 60 fps.
      FRAME_SECONDS = 1.0 / 60

      # The X11 numbering. Cocoa has its own.
      BUTTON_NAMES = { 1 => :left, 2 => :middle, 3 => :right }.freeze

      # The bits that X11 and the usual XKB keymaps of Wayland share, with the names of Cocoa.
      MODIFIER_BITS = { 1 => :shift, 4 => :control, 8 => :option, 64 => :command }.freeze
      private_constant :MODIFIER_BITS

      attr_reader :width, :height, :title

      def initialize(width, height, title = "RBGL", **_options)
        @width = width
        @height = height
        @title = title
      end

      def present(_framebuffer)
        raise NotImplementedError
      end

      def poll_events
        raise NotImplementedError
      end

      def poll_events_raw
        poll_events.filter_map { |event| event.to_h if event.respond_to?(:to_h) }
      end

      # Sleeps until poll_events has something to report, and returns true. Returns false after `timeout` seconds
      # without an event. Backends that cannot wait pause for one frame and return true.
      def wait_events(timeout = nil)
        sleep([timeout, FRAME_SECONDS].compact.min)
        true
      end

      def resize(width, height)
        @width = width
        @height = height
      end

      # The size of a framebuffer that present shows without scaling it.
      def framebuffer_size
        [@width, @height]
      end

      def should_close?
        raise NotImplementedError
      end

      def close
        raise NotImplementedError
      end

      # Backends without a screen of their own ignore these settings.
      def fullscreen=(_value)
      end

      def fullscreen?
        false
      end

      def cursor_visible=(_value)
      end

      def mouse_capture_available?
        false
      end

      def mouse_captured=(_value)
        raise BackendUnavailable, "This backend cannot capture the mouse"
      end

      def clipboard_available?
        false
      end

      def clipboard_text
        raise BackendUnavailable, "This backend cannot use the clipboard"
      end

      def clipboard_text=(_text)
        raise BackendUnavailable, "This backend cannot use the clipboard"
      end

      def set_pixels(buffer, width, height)
        bytes = validate_rgba_buffer(buffer, width, height)
        present(Engine::Framebuffer.from_rgba_bytes(width, height, bytes))
      end

      protected

      def modifier_names(mask)
        MODIFIER_BITS.filter_map { |bit, name| name if mask.to_i.anybits?(bit) }
      end

      # Calls the block with 0 to find earlier events, and then with the remaining seconds until it returns true or
      # the time is up.
      def wait_until(timeout)
        deadline = timeout && (Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout)
        remaining = 0
        until yield(remaining)
          remaining = deadline && [deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max
          return false if remaining&.zero?
        end
        true
      end

      def validate_rgba_buffer(buffer, width, height)
        bytes = String.try_convert(buffer)
        raise ArgumentError, "Pixel buffer must be a String" unless bytes

        expected_size = width * height * 4
        return bytes if bytes.bytesize == expected_size

        raise ArgumentError, "Pixel buffer size mismatch: expected #{expected_size}, got #{bytes.bytesize}"
      end
    end
  end
end
