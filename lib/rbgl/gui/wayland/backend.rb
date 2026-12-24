# frozen_string_literal: true

require_relative "connection"
require "tempfile"

module RBGL
  module GUI
    module Wayland
      class Backend < GUI::Backend
        BUFFER_WAIT_TIMEOUT = 0.25
        BUFFER_POLL_INTERVAL = 0.016

        def initialize(width, height, title = "RBGL", env: ENV, roundtrip_timeout: Connection::DEFAULT_ROUNDTRIP_TIMEOUT)
          super(width, height, title)
          @window = nil
          @retired_buffers = []
          @connection = Connection.new(env: env, roundtrip_timeout: roundtrip_timeout)
          setup_window(width, height, title)
        rescue StandardError => error
          begin
            close
          rescue StandardError
            nil
          end
          raise error
        end

        private def setup_window(w, h, t)
          surface = @connection.compositor.create_surface
          xdg_surface = @connection.xdg_wm_base.get_xdg_surface(surface)
          toplevel = xdg_surface.get_toplevel
          toplevel.set_title(t)

          @window = {
            surface: surface,
            xdg_surface: xdg_surface,
            toplevel: toplevel,
            buffers: [],
            shm_buffer: nil,
            width: w,
            height: h,
            should_close: false
          }

          surface.commit
          @connection.flush
          wait_for_initial_configure(xdg_surface)

          buffers = create_shm_buffers(w, h)
          @window[:buffers] = buffers
          @window[:shm_buffer] = buffers.first
        end

        def present(framebuffer)
          return false unless @window

          present_bytes(convert_to_wayland_format(framebuffer), framebuffer.width, framebuffer.height)
        end

        def set_pixels(buffer, width, height)
          return false unless @window

          bytes = validate_rgba_buffer(buffer, width, height)
          present_bytes(rgba_to_wayland_bytes(bytes), width, height)
        end

        private def present_bytes(buffer, width, height)
          window = @window
          return false unless window
          unless width == window[:width] && height == window[:height]
            raise ArgumentError, "Framebuffer dimensions must match the Wayland window"
          end

          buffer_object = wait_for_available_buffer(window)
          return false unless buffer_object

          buffer_object.write(buffer)

          window[:surface].damage(0, 0, width, height)
          window[:surface].attach(buffer_object, 0, 0)
          buffer_object.mark_in_use
          window[:shm_buffer] = buffer_object
          window[:surface].commit
          @connection.flush
          true
        end

        def poll_events
          @connection.dispatch_pending.flat_map { |event| [convert_event(event), scroll_event(event)].compact }
        end

        # The compositor also reports released buffers, which are no reason to draw.
        def wait_events(timeout = nil)
          wait_until(timeout) { |remaining| should_close? || @connection.pump_events(timeout: remaining).positive? }
        end

        def resize(width, height)
          window = @window
          return super unless window
          return super if window[:width] == width && window[:height] == height

          old_buffers = window.fetch(:buffers, [window[:shm_buffer]].compact)
          new_buffers = create_shm_buffers(width, height)
          window[:buffers] = new_buffers
          window[:shm_buffer] = new_buffers.first
          window[:width] = width
          window[:height] = height
          super
          (@retired_buffers ||= []).concat(old_buffers)
          old_buffers.each(&:destroy)
          @retired_buffers.reject! { |buffer| buffer.respond_to?(:destroyed?) && buffer.destroyed? }
        end

        def fullscreen=(value)
          return unless @window

          value ? @window[:toplevel].set_fullscreen : @window[:toplevel].unset_fullscreen
          @connection.flush
        end

        def fullscreen?
          !@window.nil? && !!@window[:fullscreen]
        end

        def cursor_visible=(value)
          return unless @window && @connection.seat

          @connection.seat.cursor_visible = value ? true : false
          @connection.flush
        end

        def should_close?
          @window.nil? || @window[:should_close]
        end

        def close
          window = @window
          operations = []
          if window
            window[:should_close] = true
            operations << -> { window[:toplevel].destroy }
            operations << -> { window[:xdg_surface].destroy }
            operations << -> { window[:surface].destroy }
            buffers = window.fetch(:buffers, [window[:shm_buffer]].compact) + Array(@retired_buffers)
            operations.concat(buffers.uniq.map { |buffer| -> { buffer.destroy(force: true) } })
            operations << -> { @connection.flush }
          end
          operations << -> { @connection&.close }

          error = nil
          operations.each do |operation|
            operation.call
          rescue StandardError => cleanup_error
            error ||= cleanup_error
          end
          @window = nil
          @retired_buffers = []
          raise error if error
        end

        private

        def convert_to_wayland_format(framebuffer)
          framebuffer.to_bgra_bytes
        end

        def rgba_to_wayland_bytes(buffer)
          output = String.new(capacity: buffer.bytesize, encoding: Encoding::BINARY)
          byte_index = 0
          while byte_index < buffer.bytesize
            output << buffer.getbyte(byte_index + 2) << buffer.getbyte(byte_index + 1) <<
                      buffer.getbyte(byte_index) << buffer.getbyte(byte_index + 3)
            byte_index += 4
          end
          output
        end

        def convert_event(raw)
          window = window_for_event(raw[:surface_id] || raw[:object_id])
          return nil unless window

          case raw[:type]
          when :xdg_toplevel_close
            window[:should_close] = true
            Event.new(:close)
          when :xdg_toplevel_configure
            configure_event(window, raw)
          when :key_press, :key_release
            Event.new(raw[:type], key: raw[:key], keycode: raw[:keycode], modifiers: modifiers(raw))
          when :focus, :blur
            Event.new(raw[:type])
          when :pointer_motion
            Event.new(:mouse_move, x: raw[:x], y: raw[:y], modifiers: modifiers(raw))
          when :pointer_button_press
            Event.new(:mouse_press, button: raw[:button], button_name: BUTTON_NAMES[raw[:button]], x: raw[:x], y: raw[:y], modifiers: modifiers(raw))
          when :pointer_button_release
            Event.new(:mouse_release, button: raw[:button], button_name: BUTTON_NAMES[raw[:button]], x: raw[:x], y: raw[:y], modifiers: modifiers(raw))
          when :pointer_axis
            Event.new(:mouse_scroll, x: raw[:x], y: raw[:y], axis: raw[:axis], value: raw[:value])
          end
        end

        # The compositor sends a zero size when the window may choose its own, as after full screen.
        def configure_event(window, raw)
          width, height = raw.values_at(:width, :height)
          if raw[:fullscreen] && !window[:fullscreen]
            window[:windowed_size] = window.values_at(:width, :height)
          elsif window[:fullscreen] && !raw[:fullscreen] && !(width.positive? && height.positive?)
            width, height = window[:windowed_size]
          end
          window[:fullscreen] = raw[:fullscreen]
          return unless width.positive? && height.positive?

          Event.new(:resize, width: width, height: height)
        end

        # Wayland axis values grow as the view moves; Cocoa deltas grow as the content does.
        def scroll_event(raw)
          return unless raw[:type] == :pointer_axis && window_for_event(raw[:surface_id])

          horizontal = raw[:axis] == :horizontal
          Event.new(:scroll, dx: horizontal ? -raw[:value] : 0.0, dy: horizontal ? 0.0 : -raw[:value], modifiers: modifiers(raw))
        end

        def modifiers(raw)
          modifier_names(raw[:modifiers]&.values_at(:depressed, :latched, :locked)&.reduce(:|))
        end

        def window_for_event(object_id)
          return unless @window
          return @window if @window[:toplevel].id == object_id || @window[:surface].id == object_id
        end

        def next_available_buffer(window)
          window.fetch(:buffers, [window[:shm_buffer]].compact).find(&:available?)
        end

        def wait_for_available_buffer(window)
          deadline = monotonic_time + BUFFER_WAIT_TIMEOUT

          loop do
            buffer = next_available_buffer(window)
            return buffer if buffer
            return nil if abort_buffer_wait?(window, deadline)

            pump_connection(timeout: remaining_buffer_wait(deadline))
          end
        end

        def pump_connection(timeout:)
          if @connection.respond_to?(:pump_events)
            @connection.pump_events(timeout: timeout)
          else
            sleep(timeout)
          end
        end

        def abort_buffer_wait?(window, deadline)
          window[:should_close] || monotonic_time >= deadline
        end

        def remaining_buffer_wait(deadline)
          [deadline - monotonic_time, BUFFER_POLL_INTERVAL].min.clamp(0.0, BUFFER_POLL_INTERVAL)
        end

        def monotonic_time
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        def create_shm_buffers(width, height, count = 2)
          buffers = []
          count.times { buffers << create_shm_buffer(width, height) }
          buffers
        rescue StandardError => error
          buffers&.each do |buffer|
            begin
              buffer.destroy(force: true)
            rescue StandardError
              nil
            end
          end
          raise error
        end

        def create_shm_buffer(width, height)
          size = width * height * 4

          file = create_anonymous_file(size)
          pool = @connection.shm.create_pool(file, size)
          buffer = pool.create_buffer(0, width, height, width * 4, :xrgb8888)

          ShmBuffer.new(file, pool, buffer)
        rescue StandardError => error
          begin
            buffer&.destroy(force: true)
          rescue StandardError
            nil
          end
          begin
            pool&.destroy
          rescue StandardError
            nil
          end
          file&.close unless file&.closed?
          raise error
        end

        def create_anonymous_file(size)
          file = Tempfile.new("rbgl-wayland")
          file.binmode
          file.chmod(0o600)
          file.truncate(size)
          file.unlink
          file
        end

        def wait_for_initial_configure(xdg_surface)
          configured = @connection.wait_until { xdg_surface.configured? }
          return if configured

          raise GUI::BackendUnavailable, "Wayland compositor did not configure the surface"
        end

      end
    end
  end
end
