# frozen_string_literal: true

require_relative "fixed_resolution"
require_relative "window/render_loop"
require_relative "window/event_dispatcher"

module RBGL
  module GUI
    class Window
      attr_reader :context, :backend, :width, :height, :mouse_position

      # The [dx, dy] that the mouse moved to the right and down between the last two frames.
      attr_reader :mouse_delta

      # With `resolution: [width, height]` the program always draws that many pixels, and the window scales the picture.
      def initialize(width:, height:, title: "RBGL", backend: :auto, target_fps: 60, resolution: nil, **options)
        @width, @height = resolution || [width, height]
        @title = title
        @render_loop = RenderLoop.new(target_fps: target_fps)
        @context = Engine::Context.new(width: @width, height: @height)
        @backend = build_backend(backend, width: width, height: height, title: title, **options)
        @backend = FixedResolution.new(@backend, @width, @height) if resolution
        @keys_down = {}
        @buttons_down = {}
        @mouse_delta = [0, 0].freeze
        @mouse_captured = false
        @event_handlers = Hash.new { |h, k| h[k] = [] }
        @event_dispatcher = EventDispatcher.new(
          backend: @backend,
          event_handlers: @event_handlers,
          on_event: method(:apply_event)
        )
        @closed = false
      end

      def on(event_type, &block)
        validate_event_handler!(event_type, block)
        @event_handlers[event_type] << block
      end

      # Pass `wait: true` to draw the first frame and then one after each group of events.
      def run(wait: false, &frame_callback)
        raise RuntimeError, "Window#run is one-shot and cannot be called after the window is closed" if @closed

        @render_loop.run(
          backend: @backend,
          context: @context,
          process_events: method(:process_events),
          wait:,
          &frame_callback
        )
      ensure
        original_error = $!
        begin
          close if @backend
        rescue StandardError
          raise unless original_error
        end
      end

      # Advances one frame. `now` is seconds on a monotonic timeline.
      def step(now = nil, &frame_callback)
        return false if @closed

        !!@render_loop.step(
          backend: @backend,
          context: @context,
          process_events: method(:process_events),
          now:,
          &frame_callback
        )
      end

      def stop
        @render_loop.stop
      end

      def present_framebuffer(framebuffer = nil)
        fb = framebuffer || @context.framebuffer
        @render_loop.record_present_result(@backend.present(fb))
      end

      def set_pixels(buffer, format: :rgba)
        case format
        when :rgba then @backend.set_pixels(buffer, @width, @height)
        when :bgra
          rgba = Engine::Framebuffer.from_bgra_bytes(@width, @height, buffer).to_rgba_bytes
          @backend.set_pixels(rgba, @width, @height)
        else raise ArgumentError, "Unsupported pixel format: #{format.inspect}"
        end
      end

      def metal_available?
        @backend.respond_to?(:metal_available?) && @backend.metal_available?
      end

      def native_handle
        @backend.native_handle if @backend.respond_to?(:native_handle)
      end

      # Covers the whole screen, or restores the window. A :resize event reports the new size.
      def fullscreen=(value)
        @backend.fullscreen = value
      end

      def fullscreen?
        @backend.fullscreen?
      end

      # Shows or hides the mouse cursor over the window.
      def cursor_visible=(value)
        @backend.cursor_visible = value
      end

      # Tells whether this window can capture the mouse.
      def mouse_capture_available?
        @backend.mouse_capture_available?
      end

      # Hides the mouse cursor and locks it in place while the window has focus, so that mouse_delta has no limit.
      def mouse_captured=(value)
        @backend.mouse_captured = value
        @mouse_captured = value ? true : false
      end

      def mouse_captured?
        @mouse_captured
      end

      # Tells whether this window can read and write the clipboard of the system.
      def clipboard_available?
        @backend.clipboard_available?
      end

      # Returns the text on the clipboard, or nil if it holds no text.
      def clipboard_text
        @backend.clipboard_text
      end

      def clipboard_text=(text)
        @backend.clipboard_text = text
      end

      def should_close?
        @backend.should_close?
      end

      def poll_events_raw
        @mouse_delta = [0, 0].freeze
        events = @backend.poll_events_raw
        Array(events).each do |event|
          next unless event.respond_to?(:[]) && event.respond_to?(:to_h) && event[:type]

          apply_event(Event.new(event[:type], **event.to_h.except(:type)))
        end
        events
      end

      # Sleeps until an event arrives and returns true, or returns false after `timeout` seconds. It leaves the event for
      # step or poll_events_raw. Without a timeout it waits for as long as it takes.
      def wait_events(timeout = nil)
        @backend.wait_events(timeout)
      end

      # Reports the state after the last processed or polled events.
      def key_down?(key)
        @keys_down.key?(key)
      end

      # Takes a button name, or the native number of a button without a name.
      def mouse_down?(button)
        @buttons_down.key?(button)
      end

      def close
        return if @closed

        @render_loop.stop
        @backend.close
        @closed = true
      end

      def fps
        @render_loop.fps
      end

      def dropped_frames
        @render_loop.dropped_frames
      end

      private

      def build_backend(backend, width:, height:, title:, **options)
        BackendFactory.build(backend, width: width, height: height, title: title, **options)
      end

      def process_events
        @mouse_delta = [0, 0].freeze
        @event_dispatcher.process
      end

      def apply_event(event)
        case event.type
        when :resize then apply_resize(event)
        when :key_press then @keys_down[event[:key]] = true
        when :key_release then @keys_down.delete(event[:key])
        when :mouse_press, :mouse_release, :mouse_move then apply_mouse(event)
        when :blur
          @keys_down.clear
          @buttons_down.clear
        end
      end

      def apply_mouse(event)
        @mouse_position = [event[:x], event[:y]].freeze
        button = event[:button_name] || event[:button]
        case event.type
        when :mouse_move then add_mouse_movement(event)
        when :mouse_press then @buttons_down[button] = true
        when :mouse_release then @buttons_down.delete(button)
        end
      end

      # Only a backend that can capture the mouse reports a movement, which also counts while the position is locked.
      def add_mouse_movement(event)
        last_x, last_y = @last_move_position || @mouse_position
        dx = event[:dx] || (event[:x] - last_x)
        dy = event[:dy] || (event[:y] - last_y)
        @mouse_delta = [@mouse_delta[0] + dx, @mouse_delta[1] + dy].freeze
        @last_move_position = @mouse_position
      end

      def apply_resize(event)
        @backend.resize(event.width, event.height)
        @context.resize(width: event.width, height: event.height)
        @width = event.width
        @height = event.height
      end

      def validate_event_handler!(event_type, block)
        return if block

        raise ArgumentError, "A block is required for #{event_type} handlers"
      end
    end
  end
end
