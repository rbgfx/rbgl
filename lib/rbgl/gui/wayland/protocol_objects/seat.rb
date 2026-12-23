# frozen_string_literal: true

module RBGL
  module GUI
    module Wayland
      class Seat < WaylandObject
        POINTER_CAPABILITY = 1
        KEYBOARD_CAPABILITY = 2

        attr_reader :keyboard, :pointer

        def initialize(...)
          super
          @cursor_visible = true
        end

        def cursor_visible=(value)
          @cursor_visible = value
          @pointer&.cursor_visible = value
        end

        def handle_capabilities(capabilities)
          update_pointer(capabilities & POINTER_CAPABILITY != 0)
          update_keyboard(capabilities & KEYBOARD_CAPABILITY != 0)
        end

        def destroy
          @pointer&.destroy
          @keyboard&.destroy
          release(3, since: 5)
        end

        private

        def update_pointer(available)
          @pointer ||= create_pointer if available
          return if available || !@pointer

          @pointer.destroy
          @pointer = nil
        end

        def update_keyboard(available)
          @keyboard ||= create_keyboard if available
          return if available || !@keyboard

          @keyboard.destroy
          @keyboard = nil
        end

        def create_pointer
          object_id = @connection.allocate_id
          send_request(0, Arguments.new_id(object_id))
          pointer = Pointer.new(@connection, object_id, version: @version)
          pointer.cursor_visible = @cursor_visible
          @connection.register_object(pointer)
        end

        def create_keyboard
          object_id = @connection.allocate_id
          send_request(1, Arguments.new_id(object_id))
          @connection.register_object(Keyboard.new(@connection, object_id, version: @version))
        end
      end

      class Keyboard < WaylandObject
        attr_reader :focused_surface_id, :keymap, :keymap_format, :modifiers

        def initialize(...)
          super
          @modifiers = {}
        end

        def focus(surface_id)
          @focused_surface_id = surface_id
        end

        def blur
          @focused_surface_id = nil
        end

        def handle_keymap(format, size, io)
          raise GUI::BackendUnavailable, "Wayland keymap event did not include a file descriptor" unless io

          @keymap_format = { 0 => :none, 1 => :xkb_v1 }.fetch(format, format)
          @keymap = io.read(size)&.delete_suffix("\x00")
        ensure
          io&.close
        end

        def handle_modifiers(depressed:, latched:, locked:, group:)
          @modifiers = {
            depressed: depressed,
            latched: latched,
            locked: locked,
            group: group
          }
        end

        def destroy
          release(0, since: 3)
        end
      end

      class Pointer < WaylandObject
        attr_reader :focused_surface_id, :x, :y

        def initialize(...)
          super
          @cursor_visible = true
        end

        def focus(surface_id, serial = nil)
          @focused_surface_id = surface_id
          @enter_serial = serial
          hide_cursor unless @cursor_visible
        end

        def cursor_visible=(value)
          return if @cursor_visible == value

          @cursor_visible = value
          value ? show_cursor : hide_cursor
        end

        def blur
          @focused_surface_id = nil
        end

        def move(x, y)
          @x = x
          @y = y
        end

        def destroy
          @cursor_shape&.destroy
          release(1, since: 3)
        end

        private

        def hide_cursor
          return unless @focused_surface_id

          send_request(0, Arguments.uint(@enter_serial), Arguments.object(0), Arguments.int(0), Arguments.int(0))
        end

        # Without the cursor shape protocol, the compositor shows its cursor again when the pointer leaves the window.
        def show_cursor
          return unless @focused_surface_id && @connection.cursor_shape_manager

          @cursor_shape ||= @connection.cursor_shape_manager.get_pointer(self)
          @cursor_shape.set_default(@enter_serial)
        end
      end

      class CursorShapeManager < WaylandObject
        def get_pointer(pointer)
          object_id = @connection.allocate_id
          send_request(1, Arguments.new_id(object_id), Arguments.object(pointer))
          @connection.register_object(CursorShapeDevice.new(@connection, object_id))
        end
      end

      class CursorShapeDevice < WaylandObject
        DEFAULT_SHAPE = 1

        def set_default(serial)
          send_request(1, Arguments.uint(serial), Arguments.uint(DEFAULT_SHAPE))
        end

        def destroy
          release(0)
        end
      end
    end
  end
end
