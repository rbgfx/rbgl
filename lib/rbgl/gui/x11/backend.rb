# frozen_string_literal: true

require_relative "clipboard"
require_relative "connection"
require_relative "pixel_encoder"

module RBGL
  module GUI
    module X11
      class Backend < GUI::Backend
        # X11 reports each wheel step as a button press without a distance.
        WHEEL_STEP = 10.0
        WHEEL_DELTAS = {
          4 => { dx: 0.0, dy: WHEEL_STEP },
          5 => { dx: 0.0, dy: -WHEEL_STEP },
          6 => { dx: WHEEL_STEP, dy: 0.0 },
          7 => { dx: -WHEEL_STEP, dy: 0.0 }
        }.freeze
        private_constant :WHEEL_STEP, :WHEEL_DELTAS

        def initialize(width, height, title = "RBGL", env: ENV, reply_timeout: Connection::DEFAULT_REPLY_TIMEOUT)
          super(width, height, title)
          @display = Connection.new(env["DISPLAY"] || ":0", env: env, reply_timeout: reply_timeout)
          @window = nil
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
          wid = @display.generate_id

          @display.create_window(
            depth: @display.root_depth,
            wid: wid,
            parent: @display.root,
            x: 0, y: 0,
            width: w, height: h,
            border_width: 0,
            window_class: :input_output,
            visual: @display.root_visual,
            value_mask: [:back_pixel, :event_mask],
            values: {
              back_pixel: @display.black_pixel,
              event_mask: [:exposure, :key_press, :key_release,
                           :button_press, :button_release, :pointer_motion,
                           :structure_notify, :focus_change, :property_change]
            }
          )

          @display.change_property(wid, :wm_name, :string, t)
          @display.enable_wm_delete_window(wid)
          @display.map_window(wid)
          @display.flush

          gc_id = @display.generate_id
          @display.create_gc(gc_id, wid)

          @window = {
            id: wid,
            width: w,
            height: h,
            gc: gc_id,
            should_close: false
          }
        end

        def present(framebuffer)
          return false unless @window

          buffer = convert_to_x11_format(framebuffer)
          present_bytes(buffer, framebuffer.width, framebuffer.height)
        end

        def set_pixels(buffer, width, height)
          return false unless @window

          bytes = validate_rgba_buffer(buffer, width, height)
          present_bytes(pixel_encoder.encode_rgba(bytes, width, height), width, height)
        end

        private def present_bytes(buffer, width, height)
          window = @window
          return false unless window

          @display.put_image(
            format: :z_pixmap,
            drawable: window[:id],
            gc: window[:gc],
            width: width,
            height: height,
            dst_x: 0, dst_y: 0,
            depth: @display.root_depth,
            data: buffer,
            bytes_per_line: pixel_encoder.bytes_per_line(width)
          )

          @display.flush
          true
        end

        def fullscreen=(value)
          return unless @window

          @display.request_fullscreen(@window[:id], value)
          @display.flush
        end

        def fullscreen?
          !@window.nil? && @display.fullscreen?(@window[:id])
        end

        def cursor_visible=(value)
          return unless @window

          cursor = value ? Connection::DEFAULT_CURSOR : (@blank_cursor ||= @display.create_blank_cursor(@window[:id]))
          @display.define_cursor(@window[:id], cursor)
          @display.flush
        end

        def clipboard_available?
          true
        end

        def clipboard_text
          clipboard.text if @window
        end

        def clipboard_text=(text)
          clipboard.text = text if @window
        end

        def poll_events
          events = []

          while @display.pending > 0
            raw_event = @display.next_event
            next if raw_event.nil? || clipboard.handle(raw_event)

            event = convert_event(raw_event)
            events << event if event
            next unless raw_event[:type] == :button_press && WHEEL_DELTAS.key?(raw_event[:button])

            events << Event.new(:scroll, **WHEEL_DELTAS[raw_event[:button]], modifiers: modifier_names(raw_event[:state]))
          end

          events
        end

        # The server does not keep the picture of a covered window, so an exposure also ends the wait.
        def wait_events(timeout = nil)
          wait_until(timeout) { |remaining| should_close? || @display.wait_pending(remaining) }
        end

        def should_close?
          @window.nil? || @window[:should_close]
        end

        def close
          window = @window
          operations = []
          if window
            window[:should_close] = true
            operations << -> { @display.destroy_window(window[:id]) }
            operations << -> { @display.flush }
          end
          operations << -> { @display&.close }

          error = nil
          operations.each do |operation|
            operation.call
          rescue StandardError => cleanup_error
            error ||= cleanup_error
          end
          @window = nil
          raise error if error
        end

        private

        def clipboard
          @clipboard ||= Clipboard.new(@display, @window&.fetch(:id))
        end

        def convert_to_x11_format(framebuffer)
          pixel_encoder.encode(framebuffer)
        end

        def pixel_encoder
          @pixel_encoder ||= PixelEncoder.new(
            bits_per_pixel: @display.bits_per_pixel,
            scanline_pad: @display.scanline_pad,
            visual_class: @display.visual_class,
            red_mask: @display.red_mask,
            green_mask: @display.green_mask,
            blue_mask: @display.blue_mask,
            image_byte_order: @display.image_byte_order
          )
        end

        def convert_event(raw)
          case raw[:type]
          when :key_press
            Event.new(:key_press, key: @display.key_for_keycode(raw[:keycode]), keycode: raw[:keycode], modifiers: modifier_names(raw[:state]))
          when :key_release
            Event.new(:key_release, key: @display.key_for_keycode(raw[:keycode]), keycode: raw[:keycode], modifiers: modifier_names(raw[:state]))
          when :button_press
            Event.new(:mouse_press, x: raw[:x], y: raw[:y], button: raw[:button], button_name: BUTTON_NAMES[raw[:button]], modifiers: modifier_names(raw[:state]))
          when :button_release
            Event.new(:mouse_release, x: raw[:x], y: raw[:y], button: raw[:button], button_name: BUTTON_NAMES[raw[:button]], modifiers: modifier_names(raw[:state]))
          when :motion_notify
            Event.new(:mouse_move, x: raw[:x], y: raw[:y], modifiers: modifier_names(raw[:state]))
          when :focus_in
            Event.new(:focus)
          when :focus_out
            Event.new(:blur)
          when :configure_notify
            Event.new(:resize, width: raw[:width], height: raw[:height])
          when :client_message
            return nil unless @window && raw[:window] == @window[:id]
            return nil unless raw[:message_type] == @display.wm_protocols_atom
            return nil unless raw[:data32]&.first == @display.wm_delete_window_atom

            @window[:should_close] = true
            Event.new(:close)
          else
            nil
          end
        end
      end
    end
  end
end
