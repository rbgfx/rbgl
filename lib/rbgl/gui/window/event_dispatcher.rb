# frozen_string_literal: true

module RBGL
  module GUI
    class Window
      class EventDispatcher
        def initialize(backend:, event_handlers:, on_event:)
          @backend = backend
          @event_handlers = event_handlers
          @on_event = on_event
        end

        def process
          Array(poll_events).each do |event|
            next unless event.is_a?(Event)

            @on_event.call(event)
            @event_handlers[event.type].each { |handler| handler.call(event) }
          end
        end

        private

        def poll_events
          @backend.poll_events
        end
      end
    end
  end
end
