# frozen_string_literal: true

module RBGL
  module GUI
    module X11
      # X11 keeps no clipboard. The program that copied last owns the selection and hands out its text on request.
      class Clipboard
        # How long another program may take to send its text, or the next part of a long one.
        REPLY_TIMEOUT = 1.0
        TEXT_TARGETS = %i[utf8_string utf8_text].freeze
        PROPERTY = :rbgl_clipboard
        NONE = 0
        private_constant :REPLY_TIMEOUT, :TEXT_TARGETS, :PROPERTY, :NONE

        def initialize(connection, window)
          @connection = connection
          @window = window
        end

        def text
          return @text.dup if owner?

          @connection.convert_selection(@window, :clipboard, :utf8_string, PROPERTY)
          notification = wait_for(type: :selection_notify, selection: @connection.atom(:clipboard))
          return if notification.nil? || notification[:property] == NONE

          type, bytes = @connection.take_property(@window, PROPERTY)
          return if type == NONE

          bytes = read_parts if type == @connection.atom(:incr)
          bytes&.force_encoding(Encoding::UTF_8)&.scrub
        end

        def text=(value)
          text = value.encode(Encoding::UTF_8)
          raise ArgumentError, "Clipboard text must contain valid UTF-8" unless text.valid_encoding?

          @text = text.freeze
          @connection.set_selection_owner(@window, :clipboard)
        end

        # Answers other programs. Returns true for events that only concern the clipboard.
        def handle(event)
          case event[:type]
          when :selection_request then send_text(event)
          when :selection_clear then @text = nil unless owner?
          when :selection_notify, :property_notify then nil
          else return false
          end
          true
        end

        private

        def owner?
          !@text.nil? && @connection.selection_owner(:clipboard) == @window
        end

        def wait_for(**fields)
          @connection.wait_for_event(REPLY_TIMEOUT) { |event| fields <= event }
        end

        # A long text arrives in parts. Deleting the property asks for the next part, and an empty part is the last one.
        def read_parts
          text = "".b
          while wait_for(type: :property_notify, atom: @connection.atom(PROPERTY), changed: true)
            type, bytes = @connection.take_property(@window, PROPERTY)
            next if type == NONE
            return text if bytes.empty?

            text << bytes
          end
        end

        def send_text(request)
          property = request[:property] == NONE ? request[:target] : request[:property]
          targets = TEXT_TARGETS.map { |name| @connection.atom(name) }
          type, data, format =
            if @text && targets.include?(request[:target])
              [request[:target], @text, 8]
            elsif @text && request[:target] == @connection.atom(:targets)
              [:atom, [@connection.atom(:targets), *targets], 32]
            end

          # The other program may close its window at any time.
          @connection.ignore_errors do
            @connection.replace_property(request[:requestor], property, type, data, format: format) if type
            @connection.send_selection_notify(request, type ? property : NONE)
          end
        end
      end
    end
  end
end
