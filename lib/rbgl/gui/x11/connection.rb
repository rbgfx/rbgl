# frozen_string_literal: true

require "socket"
require_relative "../backend"
require_relative "atom_cache"
require_relative "event_parser"
require_relative "key_mapper"
require_relative "request_encoder"
require_relative "setup_parser"
require_relative "transport"
require_relative "x_authority"

module RBGL
  module GUI
    module X11
      class Connection
        DEFAULT_REPLY_TIMEOUT = 5.0

        ATOM_NAMES = {
          wm_protocols: "WM_PROTOCOLS",
          wm_delete_window: "WM_DELETE_WINDOW",
          net_wm_state: "_NET_WM_STATE",
          net_wm_state_fullscreen: "_NET_WM_STATE_FULLSCREEN",
          clipboard: "CLIPBOARD",
          targets: "TARGETS",
          incr: "INCR",
          utf8_string: "UTF8_STRING",
          utf8_text: "text/plain;charset=utf-8",
          rbgl_clipboard: "RBGL_CLIPBOARD"
        }.freeze

        DEFAULT_CURSOR = 0
        ANY_TYPE = 0
        CURRENT_TIME = 0

        attr_reader :default_screen, :resource_id_base, :resource_id_mask
        attr_reader :root, :root_depth, :root_visual, :white_pixel, :black_pixel
        attr_reader :maximum_request_length, :bits_per_pixel, :scanline_pad
        attr_reader :visual_class, :red_mask, :green_mask, :blue_mask, :image_byte_order

        def initialize(display_name, env: ENV, reply_timeout: DEFAULT_REPLY_TIMEOUT)
          host, display_num, screen_num = parse_display_name(display_name)
          @socket = connect(host, display_num)
          @transport = Transport.new(@socket)
          @resource_id_counter = 0
          @pending_events = []
          @pending_replies = {}
          @sequence = 0
          @default_screen = screen_num
          @reply_timeout = reply_timeout

          handshake(host: host, display_num: display_num, env: env)
          load_keyboard_mapping
        rescue StandardError
          @transport&.close
          raise
        end

        def generate_id
          masked_counter = @resource_id_counter & @resource_id_mask
          raise GUI::BackendUnavailable, "X11 resource ID space exhausted" if masked_counter != @resource_id_counter

          id = @resource_id_base | masked_counter
          @resource_id_counter += 1
          id
        end

        def flush
          @transport.flush
        end

        def atom(name)
          atom_cache.fetch(name)
        end

        def wm_delete_window_atom
          atom(:wm_delete_window)
        end

        def wm_protocols_atom
          atom(:wm_protocols)
        end

        def enable_wm_delete_window(window)
          change_property(window, :wm_protocols, :atom, [wm_delete_window_atom], format: 32)
        end

        # Only the window manager can change the state of a mapped window, so ask it with a message to the root window.
        def request_fullscreen(window, enabled)
          data = request_encoder.client_message_data(
            @root,
            window,
            atom(:net_wm_state),
            [enabled ? 1 : 0, atom(:net_wm_state_fullscreen), 0, 1, 0]
          )
          send_request(25, data)
        end

        def fullscreen?(window)
          get_atoms(window, :net_wm_state).include?(atom(:net_wm_state_fullscreen))
        end

        def create_blank_cursor(window)
          pixmap, gc, cursor = Array.new(3) { generate_id }
          send_request(53, [pixmap, window, 1, 1].pack("VVvv"), 1)
          create_gc(gc, pixmap)
          send_request(70, [pixmap, gc, 0, 0, 1, 1].pack("VVs<s<vv"))
          send_request(93, [cursor, pixmap, pixmap, *Array.new(8, 0)].pack("VVVv8"))
          send_request(60, [gc].pack("V"))
          send_request(54, [pixmap].pack("V"))
          cursor
        end

        def define_cursor(window, cursor)
          send_request(2, [window, 0x4000, cursor].pack("VVV"))
        end

        def key_for_keycode(keycode)
          load_keyboard_mapping unless @keyboard_mapping
          keysyms = @keyboard_mapping[keycode]
          keysym = keysyms&.find { |candidate| !candidate.zero? }
          KeyMapper.key(keysym, fallback: keycode)
        end

        def pending
          @pending_events.length + @transport.pending
        end

        def wait_pending(timeout)
          @transport.wait_readable(timeout)
          pending.positive?
        end

        def create_window(depth:, wid:, parent:, x:, y:, width:, height:,
                          border_width:, window_class:, visual:, value_mask:, values:)
          depth_byte, request = request_encoder.create_window_data(
            depth: depth,
            wid: wid,
            parent: parent,
            x: x,
            y: y,
            width: width,
            height: height,
            border_width: border_width,
            window_class: window_class,
            visual: visual,
            value_mask: value_mask,
            values: values
          )
          send_request(1, request, depth_byte)
        end

        def map_window(wid)
          send_request(8, [wid].pack("V"))
        end

        def destroy_window(wid)
          send_request(4, [wid].pack("V"))
        end

        def create_gc(gc_id, drawable, values = {})
          request = request_encoder.create_gc_data(gc_id, drawable, values)
          send_request(55, request)
        end

        def put_image(format:, drawable:, gc:, width:, height:, dst_x:, dst_y:, depth:, data:, bytes_per_line:)
          maximum_data = (@maximum_request_length * 4) - 24
          if bytes_per_line > maximum_data
            raise GUI::BackendUnavailable, "An X11 image row exceeds the server request limit"
          end

          rows_per_request = [maximum_data / bytes_per_line, 1].max
          offset_y = 0
          while offset_y < height
            row_count = [rows_per_request, height - offset_y].min
            chunk = data.byteslice(offset_y * bytes_per_line, row_count * bytes_per_line)
            send_image_chunk(
              format: format,
              drawable: drawable,
              gc: gc,
              width: width,
              height: row_count,
              dst_x: dst_x,
              dst_y: dst_y + offset_y,
              depth: depth,
              data: chunk
            )
            offset_y += row_count
          end
        end

        def change_property(window, property, type, data, mode: :replace, format: 8)
          property_atom = atom(property)
          type_atom = atom(type)
          mode_val, request = request_encoder.change_property_data(
            window,
            property_atom,
            type_atom,
            data,
            mode: mode,
            format: format
          )
          send_request(18, request, mode_val)
        end

        # Writes data that can be longer than one request.
        def replace_property(window, property, type, data, format: 8)
          values = format == 8 ? data.b : data
          limit = ((@maximum_request_length * 4) - 24) / (format / 8)
          change_property(window, property, type, values[0, limit], format: format)
          (limit...values.length).step(limit) do |offset|
            change_property(window, property, type, values[offset, limit], mode: :append, format: format)
          end
        end

        def get_atoms(window, property)
          get_property(window, property, :atom).last.unpack("V*")
        end

        # Returns the type and the bytes of a property and deletes it.
        def take_property(window, property)
          get_property(window, property, ANY_TYPE, delete: true)
        end

        def set_selection_owner(window, selection)
          send_request(22, [window, atom(selection), CURRENT_TIME].pack("V3"))
          flush
        end

        def selection_owner(selection)
          sequence = send_request(23, [atom(selection)].pack("V"))
          flush
          read_reply(sequence).byteslice(8, 4).unpack1("V")
        end

        def convert_selection(window, selection, target, property)
          send_request(24, [window, atom(selection), atom(target), atom(property), CURRENT_TIME].pack("V5"))
          flush
        end

        def send_selection_notify(request, property)
          event = [31, 0, 0, *request.values_at(:time, :requestor, :selection, :target), property].pack("CCvV5").ljust(32, "\0")
          send_request(25, [request[:requestor], 0].pack("VV") + event)
        end

        # Takes the first event that the block accepts from the queue, or returns nil after `timeout` seconds.
        def wait_for_event(timeout, &block)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          loop do
            read_events
            index = @pending_events.index(&block)
            return @pending_events.delete_at(index) if index

            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            return unless remaining.positive?

            @transport.wait_readable(remaining)
          end
        end

        # Waits until the server has processed the requests of the block, and drops their errors.
        def ignore_errors
          @errors_ignored_since = @sequence
          yield
          sequence = send_request(43, "")
          flush
          read_reply(sequence)
        ensure
          @errors_ignored_since = nil
        end

        def intern_atom(name, only_if_exists: false)
          request = request_encoder.intern_atom_data(name)
          sequence = send_request(16, request, only_if_exists ? 1 : 0)
          flush

          reply = read_reply(sequence)
          reply[8, 4].unpack1("V")
        end

        def next_event
          return @pending_events.shift unless @pending_events.empty?

          read_events
          @pending_events.shift
        end

        def read_events
          while @transport.pending > 0
            event = read_event
            @pending_events << event if event
          end
        end

        def close
          @transport.close
        end

        private

        def get_property(window, property, type, delete: false)
          everything = 0x1FFFFFFF
          sequence = send_request(20, [window, atom(property), atom(type), 0, everything].pack("V5"), delete ? 1 : 0)
          flush

          reply = read_reply(sequence)
          type_atom, _bytes_after, length = reply.byteslice(8, 12).unpack("V3")
          [type_atom, reply.byteslice(32, length * reply.getbyte(1) / 8)]
        end

        def parse_display_name(name)
          if name =~ /^(?:(.*):)?(\d+)(?:\.(\d+))?$/
            host = ::Regexp.last_match(1)
            host = nil if host && host.empty?
            [host, ::Regexp.last_match(2).to_i, (::Regexp.last_match(3) || 0).to_i]
          else
            raise GUI::BackendUnavailable, "Invalid X11 display name: #{name}"
          end
        end

        def connect(host, display_num)
          if host.nil? || host.empty? || host == "unix"
            socket_path = "/tmp/.X11-unix/X#{display_num}"
            UNIXSocket.new(socket_path)
          else
            TCPSocket.new(host, 6000 + display_num)
          end
        end

        def handshake(host: nil, display_num: 0, env: ENV)
          auth_host = local_display_host?(host) ? nil : host
          cookie = XAuthority.cookie_for(host: auth_host, display_number: display_num, env: env)
          auth_name = cookie ? XAuthority::AUTH_NAME : ""
          auth_data = cookie || ""
          init_request = [0x6C, 0, 11, 0, auth_name.bytesize, auth_data.bytesize, 0].pack("CCvvvvv")
          init_request << request_encoder.pad_to_4(auth_name)
          init_request << request_encoder.pad_to_4(auth_data)

          @transport.write(init_request)
          @transport.flush

          header = @transport.read_exact(8, timeout: @reply_timeout)
          raise GUI::BackendUnavailable, "X11 connection closed during handshake" unless header&.bytesize == 8

          status = header.unpack1("C")
          unless status == 1
            reason_length = header.getbyte(1)
            reason = if reason_length.positive?
                       @transport.read_exact(pad_length(reason_length), timeout: @reply_timeout)
                                 .byteslice(0, reason_length)
                     end
            detail = reason && !reason.empty? ? ": #{reason}" : ""
            raise GUI::BackendUnavailable, "X11 connection failed#{detail}"
          end

          additional_length = header[6, 2].unpack1("v")
          data = @transport.read_exact(additional_length * 4, timeout: @reply_timeout)

          parse_server_info(data)
        rescue EOFError, IO::WaitReadable => error
          raise GUI::BackendUnavailable, "X11 handshake failed: #{error.message}"
        end

        def parse_server_info(data)
          setup = SetupParser.new.parse(data)
          screen = setup.screens.fetch(@default_screen)
          format = setup.pixmap_formats.find { |candidate| candidate.depth == screen.root_depth }
          depth = screen.depths.find { |candidate| candidate.depth == screen.root_depth }
          visual = depth&.visuals&.find { |candidate| candidate.id == screen.root_visual }
          raise GUI::BackendUnavailable, "No X11 pixmap format for root depth #{screen.root_depth}" unless format
          raise GUI::BackendUnavailable, "No X11 visual group for root depth #{screen.root_depth}" unless depth
          raise GUI::BackendUnavailable, "No X11 root visual metadata for #{screen.root_visual}" unless visual

          @resource_id_base = setup.resource_id_base
          @resource_id_mask = setup.resource_id_mask
          @maximum_request_length = setup.maximum_request_length
          @minimum_keycode = setup.minimum_keycode
          @maximum_keycode = setup.maximum_keycode
          @image_byte_order = setup.image_byte_order
          @root = screen.root
          @root_depth = screen.root_depth
          @root_visual = screen.root_visual
          @white_pixel = screen.white_pixel
          @black_pixel = screen.black_pixel
          @bits_per_pixel = format.bits_per_pixel
          @scanline_pad = format.scanline_pad
          @visual_class = visual.visual_class
          @red_mask = visual.red_mask
          @green_mask = visual.green_mask
          @blue_mask = visual.blue_mask
        rescue IndexError
          raise GUI::BackendUnavailable, "X11 screen #{@default_screen} is unavailable"
        end

        def send_request(opcode, data, extra = 0)
          @transport.write(request_encoder.request_packet(opcode, data, extra))
          next_sequence
        end

        def send_request_with_data(opcode, extra, header_data, bulk_data)
          @transport.write(request_encoder.request_packet_with_data(opcode, extra, header_data, bulk_data))
          next_sequence
        end

        def send_image_chunk(format:, drawable:, gc:, width:, height:, dst_x:, dst_y:, depth:, data:)
          format_byte, header, image_data = request_encoder.put_image_data(
            format: format,
            drawable: drawable,
            gc: gc,
            width: width,
            height: height,
            dst_x: dst_x,
            dst_y: dst_y,
            depth: depth,
            data: data
          )
          send_request_with_data(72, format_byte, header, image_data)
        end

        def load_keyboard_mapping
          count = @maximum_keycode - @minimum_keycode + 1
          request = [@minimum_keycode, count, 0].pack("CCv")
          sequence = send_request(101, request)
          flush
          reply = read_reply(sequence)
          keysyms_per_keycode = reply.getbyte(1)
          keysyms = reply.byteslice(32..).unpack("V*")
          @keyboard_mapping = {}

          count.times do |index|
            offset = index * keysyms_per_keycode
            @keyboard_mapping[@minimum_keycode + index] = keysyms.slice(offset, keysyms_per_keycode)
          end
        end

        def read_reply(expected_sequence = nil)
          return @pending_replies.delete(expected_sequence) if expected_sequence && @pending_replies.key?(expected_sequence)

          loop do
            packet = read_packet
            type = packet.getbyte(0)
            sequence = packet.byteslice(2, 2).unpack1("v")

            case type
            when 0
              handle_error(packet)
            when 1
              return packet if expected_sequence.nil? || sequence == expected_sequence

              @pending_replies[sequence] = packet
            else
              event = parse_event(packet)
              @pending_events << event if event
            end
          end
        end

        def read_event
          packet = read_packet
          type = packet.getbyte(0)
          return handle_error(packet) if type.zero?

          if type == 1
            sequence = packet.byteslice(2, 2).unpack1("v")
            @pending_replies[sequence] = packet
            return nil
          end

          parse_event(packet)
        end

        def resolve_atom(name)
          return name if name.is_a?(Integer)

          intern_atom(ATOM_NAMES.fetch(name, name.to_s))
        end

        def pad_length(len)
          ((len + 3) / 4) * 4
        end

        def local_display_host?(host)
          host.nil? || host.empty? || host == "unix"
        end

        def request_encoder
          @request_encoder ||= RequestEncoder.new
        end

        def event_parser
          @event_parser ||= EventParser.new
        end

        def atom_cache
          @atom_cache ||= AtomCache.new { |name| resolve_atom(name) }
        end

        def read_packet
          header = @transport.read_exact(32, timeout: @reply_timeout)
          return header unless header.getbyte(0) == 1

          additional = header.byteslice(4, 4).unpack1("V")
          additional.positive? ? header + @transport.read_exact(additional * 4, timeout: @reply_timeout) : header
        rescue EOFError, IO::WaitReadable => error
          raise GUI::BackendUnavailable, error.message
        end

        def parse_event(packet)
          event = event_parser.parse(packet)
          @keyboard_mapping = nil if event&.[](:type) == :mapping_notify && event[:request] == :keyboard
          event
        end

        def handle_error(packet)
          sequence = packet.byteslice(2, 2).unpack1("v")
          first = @errors_ignored_since
          return if first && ((sequence - first - 1) & 0xFFFF) < ((@sequence - first) & 0xFFFF)

          raise_protocol_error(packet)
        end

        def raise_protocol_error(packet)
          error_code = packet.getbyte(1)
          sequence = packet.byteslice(2, 2).unpack1("v")
          bad_value = packet.byteslice(4, 4).unpack1("V")
          minor_opcode = packet.byteslice(8, 2).unpack1("v")
          major_opcode = packet.getbyte(10)
          raise GUI::BackendUnavailable,
                "X11 protocol error #{error_code} for request #{sequence} " \
                "(opcode #{major_opcode}.#{minor_opcode}, value #{bad_value})"
        end

        def next_sequence
          @sequence = (@sequence + 1) & 0xFFFF
        end

      end
    end
  end
end
