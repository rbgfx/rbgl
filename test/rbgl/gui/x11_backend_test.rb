# frozen_string_literal: true

require_relative "../../test_helper"
require "rbgl/gui/x11/backend"
require "rbgl/gui/x11/connection"
require "tempfile"

class X11ConnectionTest < Test::Unit::TestCase
  class FakeSocket
    attr_reader :writes, :flush_count

    def initialize(*reads)
      @reads = reads.flatten
      @writes = []
      @flush_count = 0
      @closed = false
    end

    def write(data)
      @writes << data
      data.bytesize
    end

    def flush
      @flush_count += 1
    end

    def read(_length)
      @reads.shift
    end

    def wait_readable(_timeout = nil)
      !@reads.empty?
    end

    def read_nonblock(length, exception: false)
      return :wait_readable if @reads.empty? && !exception

      chunk = @reads.shift
      return nil if chunk.nil?
      return chunk if chunk.bytesize <= length

      @reads.unshift(chunk.byteslice(length..))
      chunk.byteslice(0, length)
    end

    def closed?
      @closed
    end

    def close
      @closed = true
    end
  end

  test "change_property supports 32-bit atom payloads" do
    connection = RBGL::GUI::X11::Connection.allocate
    sent = nil

    connection.define_singleton_method(:atom) do |name|
      {
        wm_protocols: 68,
        atom: 4
      }.fetch(name)
    end
    connection.define_singleton_method(:send_request) do |opcode, data, extra = 0|
      sent = [opcode, data, extra]
      0
    end

    connection.change_property(10, :wm_protocols, :atom, [77], format: 32)

    opcode, request, extra = sent
    window, property_atom, type_atom = request.byteslice(0, 12).unpack("V3")
    format = request.getbyte(12)
    value_count = request.byteslice(16, 4).unpack1("V")

    assert_equal 18, opcode
    assert_equal 0, extra
    assert_equal 10, window
    assert_equal 68, property_atom
    assert_equal 4, type_atom
    assert_equal 32, format
    assert_equal "\x00\x00\x00", request.byteslice(13, 3)
    assert_equal 1, value_count
    assert_equal [77].pack("V"), request[20, 4]
  end

  test "change_property encodes non-ASCII strings as protocol bytes" do
    encoder = RBGL::GUI::X11::RequestEncoder.new

    [[0x200000, "あ" * 43], [0x800000, "あ"]].each do |window, title|
      _mode, request = encoder.change_property_data(window, 39, 31, title)

      assert_equal Encoding::BINARY, request.encoding
      assert_equal title.b, request.byteslice(20, title.bytesize)
    end
  end

  test "enable_wm_delete_window writes wm protocol atom" do
    connection = RBGL::GUI::X11::Connection.allocate
    calls = []

    connection.define_singleton_method(:wm_delete_window_atom) { 77 }
    connection.define_singleton_method(:change_property) do |window, property, type, data, mode: :replace, format: 8|
      calls << [window, property, type, data, mode, format]
    end

    connection.enable_wm_delete_window(15)

    assert_equal [[15, :wm_protocols, :atom, [77], :replace, 32]], calls
  end

  test "request_fullscreen asks the window manager through the root window" do
    socket = FakeSocket.new
    connection = build_connection(socket: socket)
    connection.instance_variable_set(:@root, 0x100)
    connection.define_singleton_method(:atom) { |name| { net_wm_state: 300, net_wm_state_fullscreen: 301 }.fetch(name) }

    connection.request_fullscreen(10, true)
    connection.request_fullscreen(10, false)

    messages = socket.writes.map { |packet| packet.unpack("CCvVVCCvVVV5") }
    assert_equal(
      [1, 0].map { |action| [25, 0, 11, 0x100, 0x180000, 33, 32, 0, 10, 300, action, 301, 0, 1, 0] },
      messages
    )
  end

  test "fullscreen reads the state that the window manager set" do
    states = [[], [300], [299, 301]].map do |atoms|
      reply = [1, 32, 1, atoms.length, 4, 0, atoms.length].pack("CCvVVVV").ljust(32, "\x00") + atoms.pack("V*")
      connection = build_connection(socket: FakeSocket.new(reply))
      connection.define_singleton_method(:atom) { |name| { net_wm_state: 298, net_wm_state_fullscreen: 301, atom: 4 }.fetch(name) }
      connection.fullscreen?(10)
    end

    assert_equal [false, false, true], states
  end

  test "generate_id increments from resource base" do
    connection = build_connection
    connection.instance_variable_set(:@resource_id_base, 0x1000)
    connection.instance_variable_set(:@resource_id_mask, 0x0FFF)
    connection.instance_variable_set(:@resource_id_counter, 0)

    assert_equal 0x1000, connection.generate_id
    assert_equal 0x1001, connection.generate_id
  end

  test "generate_id raises when resource id space is exhausted" do
    connection = build_connection
    connection.instance_variable_set(:@resource_id_base, 0x1000)
    connection.instance_variable_set(:@resource_id_mask, 0x0001)
    connection.instance_variable_set(:@resource_id_counter, 0x0002)

    assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.generate_id
    end
  end

  test "flush delegates to socket" do
    socket = FakeSocket.new
    connection = build_connection(socket: socket)

    connection.flush

    assert_equal 1, socket.flush_count
  end

  test "pending reports complete X11 packets" do
    reader, writer = IO.pipe
    connection = build_connection(socket: reader)
    event = "\x00" * 32
    event.setbyte(0, 12)

    writer.write(event)
    writer.flush
    assert_equal 1, connection.pending

    assert_equal({ type: :exposure }, connection.next_event)
    assert_equal 0, connection.pending
  ensure
    reader&.close unless reader&.closed?
    writer&.close unless writer&.closed?
  end

  test "pending retains partial X11 packets without blocking" do
    reader, writer = IO.pipe
    connection = build_connection(socket: reader)
    event = "\x00" * 32
    event.setbyte(0, 12)

    writer.write(event.byteslice(0, 1))
    writer.flush
    assert_equal 0, connection.pending

    writer.write(event.byteslice(1..))
    writer.flush
    assert_equal 1, connection.pending
    assert_equal({ type: :exposure }, connection.next_event)
  ensure
    reader&.close unless reader&.closed?
    writer&.close unless writer&.closed?
  end

  test "create_window encodes window attributes and event masks" do
    connection = build_connection
    sent = nil
    connection.define_singleton_method(:send_request) do |opcode, data, extra = 0|
      sent = [opcode, data, extra]
      0
    end

    connection.create_window(
      depth: 24,
      wid: 10,
      parent: 1,
      x: 2, y: 3,
      width: 320, height: 240,
      border_width: 0,
      window_class: :input_output,
      visual: 99,
      value_mask: [:back_pixel, :event_mask],
      values: {
        back_pixel: 0,
        event_mask: [:exposure, :key_press, :key_release, :button_press,
                     :button_release, :pointer_motion, :structure_notify]
      }
    )

    opcode, data, extra = sent
    assert_equal 1, opcode
    assert_equal 24, extra
    assert_equal 36, data.bytesize
    assert_equal [2, 3], data.byteslice(8, 4).unpack("s<s<")
  end

  test "create_window rejects unknown event masks" do
    connection = build_connection

    assert_raise(KeyError) do
      connection.create_window(
        depth: 24,
        wid: 10,
        parent: 1,
        x: 0,
        y: 0,
        width: 1,
        height: 1,
        border_width: 0,
        window_class: :input_output,
        visual: 99,
        value_mask: [:event_mask],
        values: { event_mask: [:unknown] }
      )
    end
  end

  test "map_window destroy_window and create_gc delegate through send_request" do
    connection = build_connection
    sent = []
    connection.define_singleton_method(:send_request) do |opcode, data, extra = 0|
      sent << [opcode, data, extra]
    end

    connection.map_window(10)
    connection.destroy_window(11)
    connection.create_gc(12, 13, foreground: 1, background: 2)

    assert_equal 3, sent.size
    assert_equal [8, [10].pack("V"), 0], sent[0]
    assert_equal [4, [11].pack("V"), 0], sent[1]
    assert_equal 55, sent[2][0]
  end

  test "put_image forwards bulk image data with each format selector" do
    connection = build_connection
    sent = []
    connection.define_singleton_method(:send_request_with_data) do |opcode, extra, header_data, bulk_data|
      sent << [opcode, extra, header_data, bulk_data]
    end

    { bitmap: 0, xy_pixmap: 1, z_pixmap: 2 }.each do |format, expected_extra|
      connection.put_image(
        format: format,
        drawable: 1,
        gc: 2,
        width: 3,
        height: 1,
        dst_x: 5,
        dst_y: 6,
        depth: 24,
        data: "pixels",
        bytes_per_line: 6
      )

      opcode, extra, header_data, bulk_data = sent.last
      assert_equal 72, opcode
      assert_equal expected_extra, extra
      assert_equal "pixels", bulk_data
      assert_equal 20, header_data.bytesize
    end


    assert_raise(KeyError) do
      connection.put_image(
        format: :other,
        drawable: 1,
        gc: 2,
        width: 1,
        height: 1,
        dst_x: 0,
        dst_y: 0,
        depth: 24,
        data: "xxxx",
        bytes_per_line: 4
      )
    end
  end

  test "put_image splits image rows to respect the server request limit" do
    connection = build_connection
    connection.instance_variable_set(:@maximum_request_length, 10)
    sent = []
    connection.define_singleton_method(:send_request_with_data) do |_opcode, _extra, header, data|
      sent << [header, data]
    end

    connection.put_image(
      format: :z_pixmap,
      drawable: 1,
      gc: 2,
      width: 2,
      height: 5,
      dst_x: 3,
      dst_y: 4,
      depth: 24,
      data: "x" * 40,
      bytes_per_line: 8
    )

    assert_equal 3, sent.size
    assert_equal [2, 2, 3, 4], sent[0][0].byteslice(8, 8).unpack("vvs<s<")
    assert_equal [2, 2, 3, 6], sent[1][0].byteslice(8, 8).unpack("vvs<s<")
    assert_equal [2, 1, 3, 8], sent[2][0].byteslice(8, 8).unpack("vvs<s<")
    assert_equal [16, 16, 8], sent.map { |_header, data| data.bytesize }
  end

  test "put_image rejects rows larger than the server request limit" do
    connection = build_connection
    connection.instance_variable_set(:@maximum_request_length, 10)

    assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.put_image(
        format: :z_pixmap,
        drawable: 1,
        gc: 2,
        width: 5,
        height: 1,
        dst_x: 0,
        dst_y: 0,
        depth: 24,
        data: "x" * 20,
        bytes_per_line: 20
      )
    end
  end

  test "request encoder packs 8 16 and 32 bit property values" do
    encoder = RBGL::GUI::X11::RequestEncoder.new

    bytes8, count8 = encoder.pack_property_data("abc", 8)
    bytes16, count16 = encoder.pack_property_data([1, 2], 16)
    bytes32, count32 = encoder.pack_property_data([3, 4], 32)

    assert_equal "abc", bytes8
    assert_equal 3, count8
    assert_equal [1, 2].pack("v*"), bytes16
    assert_equal 2, count16
    assert_equal [3, 4].pack("V*"), bytes32
    assert_equal 2, count32

    assert_raise(ArgumentError) do
      encoder.pack_property_data([1], 64)
    end
  end

  test "intern_atom reads atom id from reply" do
    reply = "\x01" + ("\x00" * 7) + [77].pack("V") + ("\x00" * 20)
    socket = FakeSocket.new(reply)
    connection = build_connection(socket: socket)
    sent = nil
    connection.define_singleton_method(:send_request) do |opcode, data, extra = 0|
      sent = [opcode, data, extra]
      0
    end

    atom = connection.intern_atom("WM_PROTOCOLS", only_if_exists: true)

    assert_equal 77, atom
    assert_equal 16, sent[0]
    assert_equal 1, sent[2]
    assert_equal 1, socket.flush_count
  end

  test "next_event returns queued events and reads from socket when needed" do
    connection = build_connection
    connection.instance_variable_set(:@pending_events, [{ type: :queued }])

    assert_equal({ type: :queued }, connection.next_event)

    connection.instance_variable_set(:@pending_events, [])
    payload = "\x00" * 32
    payload.setbyte(0, 12)
    socket = FakeSocket.new(payload)
    connection.instance_variable_set(:@socket, socket)
    connection.instance_variable_set(:@transport, RBGL::GUI::X11::Transport.new(socket))

    assert_equal({ type: :exposure }, connection.next_event)
  end

  test "parse_display_name accepts unix and tcp formats and rejects invalid names" do
    connection = build_connection

    assert_equal [nil, 0, 0], connection.send(:parse_display_name, ":0")
    assert_equal ["host", 1, 2], connection.send(:parse_display_name, "host:1.2")

    assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.send(:parse_display_name, "invalid-display")
    end
  end

  test "handshake raises backend unavailable on protocol failure" do
    socket = FakeSocket.new("\x00" * 8)
    connection = build_connection(socket: socket)

    assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.send(:handshake)
    end

    assert_equal 12, socket.writes.first.bytesize
  end

  test "handshake includes a matching MIT magic cookie" do
    cookie = "0123456789abcdef"
    authority = Tempfile.new("rbgl-xauthority")
    authority.binmode
    authority.write(
      [RBGL::GUI::X11::XAuthority::FAMILY_LOCAL].pack("n") +
      xauthority_field(Socket.gethostname) +
      xauthority_field("0") +
      xauthority_field(RBGL::GUI::X11::XAuthority::AUTH_NAME) +
      xauthority_field(cookie)
    )
    authority.flush
    socket = FakeSocket.new("\x00" * 8)
    connection = build_connection(socket: socket)

    assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.send(
        :handshake,
        host: nil,
        display_num: 0,
        env: { "XAUTHORITY" => authority.path }
      )
    end

    setup = socket.writes.first
    _order, _padding, major, minor, name_length, data_length, = setup.unpack("CCvvvvv")
    name_offset = 12
    data_offset = name_offset + ((name_length + 3) / 4) * 4
    assert_equal 11, major
    assert_equal 0, minor
    assert_equal RBGL::GUI::X11::XAuthority::AUTH_NAME, setup.byteslice(name_offset, name_length)
    assert_equal cookie, setup.byteslice(data_offset, data_length)
  ensure
    authority&.close!
  end

  test "Xauthority retries entries safely when the file is malformed" do
    authority = Tempfile.new("rbgl-bad-xauthority")
    authority.binmode
    authority.write("\x00")
    authority.flush

    cookie = RBGL::GUI::X11::XAuthority.cookie_for(
      host: nil,
      display_number: 0,
      env: { "XAUTHORITY" => authority.path }
    )

    assert_nil cookie
  ensure
    authority&.close!
  end

  test "Xauthority accepts wildcard displays and local FQDN variants" do
    cookie = "wildcard-cookie"
    data = xauthority_entry(
      RBGL::GUI::X11::XAuthority::FAMILY_LOCAL,
      "#{Socket.gethostname.split('.').first}.example.test",
      "",
      cookie
    )

    resolved = RBGL::GUI::X11::XAuthority.new(data).cookie_for(host: nil, display_number: 42)

    assert_equal cookie, resolved
  end

  test "Xauthority matches IPv6 entries" do
    cookie = "ipv6-cookie"
    data = xauthority_entry(
      RBGL::GUI::X11::XAuthority::FAMILY_INTERNET6,
      IPAddr.new("::1").hton,
      "0",
      cookie
    )

    resolved = RBGL::GUI::X11::XAuthority.new(data).cookie_for(host: "::1", display_number: 0)

    assert_equal cookie, resolved
  end

  test "parse_server_info extracts root screen metadata" do
    connection = build_connection
    data = build_setup_data

    connection.send(:parse_server_info, data)

    assert_equal 0x1000, connection.resource_id_base
    assert_equal 0x0FFF, connection.resource_id_mask
    assert_equal 10, connection.root
    assert_equal 24, connection.root_depth
    assert_equal 20, connection.root_visual
    assert_equal 65_535, connection.maximum_request_length
    assert_equal 32, connection.bits_per_pixel
    assert_equal 32, connection.scanline_pad
    assert_equal :little, connection.image_byte_order

    setup = RBGL::GUI::X11::SetupParser.new.parse(data)
    assert_equal 24, setup.screens.first.depths.first.depth
  end

  test "setup parser preserves the server image byte order" do
    data = build_setup_data
    data.setbyte(22, 1)

    setup = RBGL::GUI::X11::SetupParser.new.parse(data)

    assert_equal :big, setup.image_byte_order
  end

  test "parse_server_info honors the DISPLAY screen number" do
    data = build_setup_data
    second_screen = data.byteslice(40, 72).dup
    second_screen[0, 4] = [11].pack("V")
    second_screen[32, 4] = [21].pack("V")
    second_screen[48, 4] = [21].pack("V")
    data.setbyte(20, 2)
    data << second_screen
    connection = build_connection
    connection.instance_variable_set(:@default_screen, 1)

    connection.send(:parse_server_info, data)

    assert_equal 11, connection.root
    assert_equal 21, connection.root_visual
  end

  test "parse_server_info rejects unavailable DISPLAY screens" do
    connection = build_connection
    connection.instance_variable_set(:@default_screen, 1)

    error = assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.send(:parse_server_info, build_setup_data)
    end

    assert_includes error.message, "screen 1"
  end

  test "send_request and send_request_with_data write padded packets" do
    socket = FakeSocket.new
    connection = build_connection(socket: socket)

    connection.send(:send_request, 10, "abc", 2)
    connection.send(:send_request_with_data, 11, 3, "head", "body")

    assert_equal 2, socket.writes.size
    assert_equal 8, socket.writes[0].bytesize
    assert_equal 12, socket.writes[1].bytesize
  end

  test "request encoder rejects overflowing core protocol lengths" do
    encoder = RBGL::GUI::X11::RequestEncoder.new

    assert_raise(ArgumentError) do
      encoder.request_packet_with_data(72, 2, "", "x" * (65_535 * 4))
    end
  end

  test "read_reply appends additional payload bytes" do
    header = "\x01" + ("\x00" * 3) + [1].pack("V") + ("\x00" * 24)
    socket = FakeSocket.new(header, "data")
    connection = build_connection(socket: socket)

    reply = connection.send(:read_reply)

    assert_equal 36, reply.bytesize
    assert_equal "data", reply[-4, 4]
  end

  test "read_reply queues events that arrive before the expected reply" do
    event = "\x00" * 32
    event.setbyte(0, 12)
    reply = "\x00" * 32
    reply.setbyte(0, 1)
    reply[2, 2] = [5].pack("v")
    connection = build_connection(socket: FakeSocket.new(event, reply))

    result = connection.send(:read_reply, 5)

    assert_equal reply, result
    assert_equal({ type: :exposure }, connection.next_event)
  end

  test "read_reply raises contextual X11 protocol errors" do
    error_packet = "\x00" * 32
    error_packet.setbyte(1, 3)
    error_packet[2, 2] = [7].pack("v")
    error_packet[4, 4] = [99].pack("V")
    error_packet[8, 2] = [2].pack("v")
    error_packet.setbyte(10, 16)
    connection = build_connection(socket: FakeSocket.new(error_packet))

    error = assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.send(:read_reply, 7)
    end

    assert_includes error.message, "request 7"
    assert_includes error.message, "opcode 16.2"
  end

  test "an error names its request, its operation, and the wrong value" do
    packet = [0, 3, 0x0107, 0x01020304, 0x0205, 16].pack("CCvVvC").ljust(32, "\0")
    connection = build_connection(socket: FakeSocket.new(packet))

    assert_raise_message("X11 protocol error 3 for request 263 (opcode 16.517, value 16909060)") { connection.send(:read_reply, 7) }
  end

  test "only errors of the ignored requests are ignored" do
    error = ->(sequence) { [0, 3, sequence].pack("CCv").ljust(32, "\0") }
    { 5 => 7, 65_534 => 1 }.each do |first, last|
      connection = build_connection
      connection.instance_variable_set(:@errors_ignored_since, first)
      connection.instance_variable_set(:@sequence, first + 3)

      [first + 1, last].each { |sequence| assert_nil connection.send(:handle_error, error.call(sequence & 0xFFFF)) }
      assert_raise(RBGL::GUI::BackendUnavailable) { connection.send(:handle_error, error.call(first)) }
    end
  end

  test "a screen without a usable description of its colors is reported" do
    { [32, [16].pack("C")] => "No X11 pixmap format for root depth 24", [80, [16].pack("C")] => "No X11 visual group for root depth 24",
      [88, [21].pack("V")] => "No X11 root visual metadata for 20" }.each do |(place, bytes), message|
      data = build_setup_data
      data[place, bytes.bytesize] = bytes

      assert_raise_message(message) { build_connection.send(:parse_server_info, data) }
    end
  end

  test "read_reply times out instead of blocking forever" do
    connection = build_connection

    error = assert_raise(RBGL::GUI::BackendUnavailable) do
      connection.send(:read_reply, 1)
    end

    assert_match(/resource temporarily unavailable|readable/i, error.message)
  end

  test "transport buffers partial X11 packets" do
    reader, writer = IO.pipe
    transport = RBGL::GUI::X11::Transport.new(reader)

    writer.write("hello")
    writer.flush
    assert_equal 0, transport.pending

    writer.write("!!!")
    writer.flush

    assert_equal "hello!!!", transport.read_exact(8)
    assert_equal 0, transport.pending
  ensure
    reader&.close unless reader&.closed?
    writer&.close unless writer&.closed?
  end

  test "transport waits for a complete X11 reply payload" do
    reader, writer = IO.pipe
    transport = RBGL::GUI::X11::Transport.new(reader)
    reply = "\x01" + ("\x00" * 3) + [1].pack("V") + ("\x00" * 24)

    writer.write(reply)
    writer.flush
    assert_equal 0, transport.pending

    writer.write("data")
    writer.flush
    assert_equal 1, transport.pending
  ensure
    reader&.close unless reader&.closed?
    writer&.close unless writer&.closed?
  end

  test "read_event parses X11 event payloads" do
    connection = build_connection

    events = [
      [[2, 65], ->(data) { data[1, 1] = [65].pack("C") }, { type: :key_press, keycode: 65, state: 0 }],
      [[3, 66], ->(data) { data[1, 1] = [66].pack("C") }, { type: :key_release, keycode: 66, state: 0 }],
      [[4, 1], ->(data) { data[1, 1] = [1].pack("C"); data[24, 4] = [10, 20].pack("ss") }, { type: :button_press, x: 10, y: 20, button: 1, state: 0 }],
      [[5, 2], ->(data) { data[1, 1] = [2].pack("C"); data[24, 4] = [11, 21].pack("ss") }, { type: :button_release, x: 11, y: 21, button: 2, state: 0 }],
      [[6, 0], ->(data) { data[24, 4] = [12, 22].pack("ss") }, { type: :motion_notify, x: 12, y: 22, state: 0 }],
      [[9, 0], ->(_data) {}, { type: :focus_in }],
      [[10, 0], ->(_data) {}, { type: :focus_out }],
      [[12, 0], ->(_data) {}, { type: :exposure }],
      [[22, 0], ->(data) { data[20, 4] = [320, 240].pack("vv") }, { type: :configure_notify, width: 320, height: 240 }],
      [
        [33, 32],
        lambda do |data|
          data[1, 1] = [32].pack("C")
          data[4, 4] = [7].pack("V")
          data[8, 4] = [68].pack("V")
          data[12, 20] = [77, 1, 2, 3, 4].pack("V5")
        end,
        { type: :client_message, format: 32, window: 7, message_type: 68, data32: [77, 1, 2, 3, 4] }
      ],
      [
        [34, 1],
        ->(data) { data.setbyte(1, 1); data.setbyte(4, 8); data.setbyte(5, 2) },
        { type: :mapping_notify, request: :keyboard, first_keycode: 8, count: 2 }
      ],
      [[99, 0], ->(_data) {}, { type: :unknown, code: 99 }]
    ]

    events.each do |(type, _code), builder, expected|
      payload = "\x00" * 32
      payload[0, 1] = [type].pack("C")
      builder.call(payload)
      socket = FakeSocket.new(payload)
      connection.instance_variable_set(:@socket, socket)
      connection.instance_variable_set(:@transport, RBGL::GUI::X11::Transport.new(socket))

      assert_equal expected, connection.send(:read_event)
    end
  end

  test "atom resolves built-ins caches protocol atoms and passes through integers" do
    connection = build_connection
    interned = []
    connection.define_singleton_method(:intern_atom) do |name, only_if_exists: false|
      interned << [name, only_if_exists]
      {
        "WM_PROTOCOLS" => 68,
        "WM_DELETE_WINDOW" => 69,
        "custom" => 70
      }.fetch(name)
    end

    assert_equal 39, connection.atom(:wm_name)
    assert_equal 31, connection.atom(:string)
    assert_equal 4, connection.atom(:atom)
    assert_equal 68, connection.atom(:wm_protocols)
    assert_equal 68, connection.wm_protocols_atom
    assert_equal 69, connection.wm_delete_window_atom
    assert_equal 5, connection.atom(5)
    assert_equal 70, connection.atom(:custom)
    assert_equal 68, connection.atom(:wm_protocols)
    assert_equal 69, connection.atom(:wm_delete_window)
    assert_equal 3, interned.size
  end

  test "atom cache memoizes zero resolutions" do
    resolutions = [0, 77]
    cache = RBGL::GUI::X11::AtomCache.new { resolutions.shift }

    assert_equal 0, cache.fetch(:optional)
    assert_equal 0, cache.fetch(:optional)
    assert_equal [77], resolutions
  end

  test "keyboard MappingNotify invalidates the cached server mapping" do
    payload = "\x00" * 32
    payload.setbyte(0, 34)
    payload.setbyte(1, 1)
    connection = build_connection(socket: FakeSocket.new(payload))
    connection.instance_variable_set(:@keyboard_mapping, { 8 => [0x61] })

    event = connection.send(:read_event)

    assert_equal :mapping_notify, event[:type]
    assert_nil connection.instance_variable_get(:@keyboard_mapping)
  end

  test "key_for_keycode loads and caches the server keyboard mapping" do
    reply = "\x00" * 48
    reply.setbyte(0, 1)
    reply.setbyte(1, 2)
    reply[2, 2] = [1].pack("v")
    reply[4, 4] = [4].pack("V")
    reply[32, 16] = [0xFF1B, 0, 0x61, 0x41].pack("V4")
    socket = FakeSocket.new(reply)
    connection = build_connection(socket: socket)
    connection.instance_variable_set(:@minimum_keycode, 8)
    connection.instance_variable_set(:@maximum_keycode, 9)

    assert_equal :escape, connection.key_for_keycode(8)
    assert_equal :a, connection.key_for_keycode(9)
    assert_equal 1, socket.writes.size
    assert_equal 101, socket.writes.first.getbyte(0)
  end

  test "key mapper normalizes common keysyms and preserves unknown codes" do
    assert_equal :left, RBGL::GUI::X11::KeyMapper.key(0xFF51, fallback: 113)
    assert_equal :one, RBGL::GUI::X11::KeyMapper.key(0x31, fallback: 10)
    assert_equal :a, RBGL::GUI::X11::KeyMapper.key(0x41, fallback: 38)
    assert_equal 200, RBGL::GUI::X11::KeyMapper.key(0, fallback: 200)
  end

  test "keysyms of letters, digits and the space have the names of the keys" do
    names = [0x20, *0x30..0x39, *0x41..0x5A, *0x61..0x7A].map { |keysym| RBGL::GUI::X11::KeyMapper.key(keysym, fallback: nil) }
    around = [0x1F, 0x21, 0x3A, 0x40, 0x7B].map { |keysym| RBGL::GUI::X11::KeyMapper.key(keysym, fallback: nil) }

    assert_equal %i[space zero one two three four five six seven eight nine] + [*:a..:z] * 2, names
    assert_equal [nil] * 5, around
  end

  test "keys that every keyboard has are named alike on X11, Wayland, and Cocoa" do
    require "rbgl/gui/cocoa/key_mapper"
    require "rbgl/gui/wayland/input_mapper"
    # [name, keysym, evdev code, Cocoa code], from the headers of the three systems.
    [
      [:minus, 0x2D, 12, 27], [:left_bracket, 0x5B, 26, 33], [:quote, 0x27, 40, 39], [:grave, 0x60, 41, 50],
      [:period, 0x2E, 52, 47], [:slash, 0x2F, 53, 44], [:keypad_multiply, 0xFFAA, 55, 67], [:caps_lock, 0xFFE5, 58, 57],
      [:keypad_eight, 0xFFB8, 72, 91], [:keypad_eight, 0xFF97, 72, 91], [:keypad_five, 0xFF9D, 76, 87],
      [:keypad_zero, 0xFF9E, 82, 82], [:keypad_decimal, 0xFF9F, 83, 65], [:keypad_enter, 0xFF8D, 96, 76],
      [:left_meta, 0xFFEB, 125, 55], [:right_alt, 0xFE03, 100, 61], [:menu, 0xFF67, 127, 110], [:f20, 0xFFD1, 190, 90],
      [:kana, 0xFF27, 93, 104], [:yen, 0xA5, 124, 93], [:underscore, 0x5F, 89, 94], [:volume_up, 0x1008FF13, 115, 72]
    ].each do |name, keysym, evdev, cocoa|
      names = [RBGL::GUI::X11::KeyMapper.key(keysym, fallback: 0), RBGL::GUI::Wayland::InputMapper.key(evdev), RBGL::GUI::Cocoa::KeyMapper.key(cocoa)]
      assert_equal [name] * 3, names
    end
    assert_equal %i[section keypad_comma eisu], [10, 95, 102].map { |code| RBGL::GUI::Cocoa::KeyMapper.key(code) }
  end

  test "pixel encoder uses visual masks and scanline padding" do
    framebuffer = RBGL::Engine::Framebuffer.new(1, 1)
    framebuffer.set_pixel(0, 0, Larb::Color.red)
    encoder = RBGL::GUI::X11::PixelEncoder.new(
      bits_per_pixel: 24,
      scanline_pad: 32,
      visual_class: 4,
      red_mask: 0xFF0000,
      green_mask: 0x00FF00,
      blue_mask: 0x0000FF
    )

    bytes = encoder.encode(framebuffer)

    assert_equal [0, 0, 255, 0], bytes.bytes
    assert_equal 4, encoder.bytes_per_line(1)
    assert_equal 3, encoder.bytes_per_pixel
  end

  test "pixel encoder rejects indexed color visuals" do
    assert_raise(RBGL::GUI::BackendUnavailable) do
      RBGL::GUI::X11::PixelEncoder.new(
        bits_per_pixel: 8,
        scanline_pad: 8,
        visual_class: 3,
        red_mask: 0,
        green_mask: 0,
        blue_mask: 0
      )
    end
  end

  test "pixel encoder exposes stride before encoding" do
    encoder = RBGL::GUI::X11::PixelEncoder.new(
      bits_per_pixel: 24,
      scanline_pad: 32,
      visual_class: 4,
      red_mask: 0xFF0000,
      green_mask: 0x00FF00,
      blue_mask: 0x0000FF
    )

    assert_equal 8, encoder.bytes_per_line(2)
  end

  test "pixel encoder uses the direct BGRA path for standard visuals" do
    framebuffer = RBGL::Engine::Framebuffer.new(1, 1)
    framebuffer.set_pixel(0, 0, Larb::Color.new(1.0, 0.5, 0.0, 0.25))
    encoder = RBGL::GUI::X11::PixelEncoder.new(
      bits_per_pixel: 32,
      scanline_pad: 32,
      visual_class: 4,
      red_mask: 0xFF0000,
      green_mask: 0x00FF00,
      blue_mask: 0x0000FF
    )

    assert_equal [0, 128, 255, 64], encoder.encode(framebuffer).bytes
    assert_equal [0, 128, 255, 64], encoder.encode_rgba("\xFF\x80\x00\x40", 1, 1).bytes
  end

  test "pixel encoder respects big endian image order for arbitrary visuals" do
    encoder = RBGL::GUI::X11::PixelEncoder.new(
      bits_per_pixel: 24,
      scanline_pad: 8,
      visual_class: 4,
      red_mask: 0xFF0000,
      green_mask: 0x00FF00,
      blue_mask: 0x0000FF,
      image_byte_order: :big
    )

    assert_equal [255, 128, 0], encoder.encode_rgba("\xFF\x80\x00\xFF", 1, 1).bytes
  end

  test "pixel encoder writes each row of a picture for every kind of screen" do
    colors = [[255, 0, 0, 255], [8, 252, 16, 255], [0, 128, 255, 255], [90, 60, 30, 255], [255, 255, 255, 255], [1, 2, 3, 255]]
    rgba = colors.flatten.pack("C*")
    framebuffer = RBGL::Engine::Framebuffer.from_rgba_bytes(3, 2, rgba)
    full = ->(r, g, b) { (r << 16) | (g << 8) | b }
    high = ->(r, g, b) { ((r * 31 / 255.0).round << 11) | ((g * 63 / 255.0).round << 5) | (b * 31 / 255.0).round }
    [
      [32, 32, [0xFF0000, 0xFF00, 0xFF], full, ->(pixel) { [pixel | 0xFF000000].pack("V") }, 0],
      [32, 64, [0xFF0000, 0xFF00, 0xFF], full, ->(pixel) { [pixel | 0xFF000000].pack("V") }, 4],
      [32, 32, [0xFF, 0xFF00, 0xFF0000], ->(r, g, b) { full.call(b, g, r) }, ->(pixel) { [pixel].pack("V") }, 0],
      [24, 32, [0xFF0000, 0xFF00, 0xFF], full, ->(pixel) { [pixel].pack("V")[0, 3] }, 3],
      [16, 32, [0xF800, 0x7E0, 0x1F], high, ->(pixel) { [pixel].pack("v") }, 2]
    ].each do |bits, pad, (red, green, blue), pack, bytes, padding|
      encoder = RBGL::GUI::X11::PixelEncoder.new(bits_per_pixel: bits, scanline_pad: pad, visual_class: 4, red_mask: red, green_mask: green, blue_mask: blue)
      expected = colors.each_slice(3).map { |row| row.map { |r, g, b, _| bytes.call(pack.call(r, g, b)) }.join + ("\0" * padding) }.join.b

      assert_equal [expected] * 2, [encoder.encode(framebuffer), encoder.encode_rgba(rgba, 3, 2)], "#{bits} bits, rows in units of #{pad}"
    end
  end

  test "pixel encoder names what it does not support" do
    usual = { bits_per_pixel: 32, scanline_pad: 32, visual_class: 4, red_mask: 0xFF0000, green_mask: 0xFF00, blue_mask: 0xFF }
    { { visual_class: 3 } => /TrueColor/, { bits_per_pixel: 8 } => /pixel width: 8/, { image_byte_order: :middle } => /byte order: middle/, { green_mask: 0 } => /empty color mask/ }.each do |change, message|
      assert_raise_message(message) { RBGL::GUI::X11::PixelEncoder.new(**usual, **change) }
    end
  end

  test "setup parser rejects a response that ends early" do
    data = build_setup_data
    parser = RBGL::GUI::X11::SetupParser.new

    assert_equal 1, parser.parse(data).screens.length
    data.bytesize.times { |length| assert_raise_message("Truncated X11 setup response") { parser.parse(data[0, length]) } }
  end

  test "a graphics context gets the colors that are given" do
    encoder = RBGL::GUI::X11::RequestEncoder.new

    { {} => [0], { foreground: 7 } => [4, 7], { background: 9 } => [8, 9], { foreground: 7, background: 9 } => [12, 7, 9] }.each do |colors, values|
      assert_equal [1, 2, *values], encoder.create_gc_data(1, 2, colors).unpack("V*")
    end
  end

  test "requests are filled up to four bytes and end at the limit of the protocol" do
    encoder = RBGL::GUI::X11::RequestEncoder.new

    assert_equal ["", "a\0\0\0", "ab\0\0", "abc\0", "abcd", "abcde\0\0\0"], (0..5).map { |length| encoder.pad_to_4("abcde"[0, length]) }
    assert_equal [[1, 0, 1], [1, 0, 2], [1, 0, 2], [1, 0, 3]], [0, 1, 4, 5].map { |length| encoder.request_packet(1, "x" * length).unpack("CCv") }
    assert_equal [1, 0, 65_535], encoder.request_packet(1, "\0" * 262_136).unpack("CCv")
    assert_raise(ArgumentError) { encoder.request_packet(1, "\0" * 262_137) }
  end

  test "a property that is longer than a request is sent in full requests" do
    connection = build_connection
    connection.instance_variable_set(:@maximum_request_length, 10)
    sent = []
    connection.define_singleton_method(:send_request) { |_opcode, data, mode = 0| sent << [mode, data.byteslice(20..)] }

    connection.replace_property(1, 2, 3, "a" * 16 + "b" * 16 + "c", format: 8)
    connection.replace_property(1, 2, 3, [1, 2, 3, 4, 5], format: 32)

    assert_equal [[0, "a" * 16], [2, "b" * 16], [2, "c"]], sent.first(3).map { |mode, bytes| [mode, bytes.delete("\0")] }
    assert_equal [[0, [1, 2, 3, 4]], [2, [5]]], sent.drop(3).map { |mode, bytes| [mode, bytes.unpack("V*")] }
  end

  test "a reply that arrives between events waits for its request" do
    reply = [1, 0, 5].pack("CCv").ljust(32, "\0")
    connection = build_connection(socket: FakeSocket.new(reply + [9].pack("C").ljust(32, "\0")))

    assert_equal({ type: :focus_in }, connection.next_event)
    assert_equal reply, connection.send(:read_reply, 5)
    assert_raise(RBGL::GUI::BackendUnavailable) { connection.send(:read_reply, 5) }
  end

  test "selection events are read completely" do
    parser = RBGL::GUI::X11::EventParser.new
    packet = ->(type, *values) { [type, 0, 0, *values].pack("CCvV*").ljust(32, "\0") }

    assert_equal({ type: :selection_clear }, parser.parse(packet.call(29)))
    assert_equal({ type: :selection_request, time: 1, requestor: 3, selection: 4, target: 5, property: 6 }, parser.parse(packet.call(30, 1, 2, 3, 4, 5, 6)))
    assert_equal({ type: :selection_notify, selection: 3, target: 4, property: 5 }, parser.parse(packet.call(31, 1, 2, 3, 4, 5)))
    assert_equal({ type: :property_notify, atom: 2, changed: true }, parser.parse(packet.call(28, 1, 2, 3, 0)))
    assert_equal %i[modifier keyboard pointer unknown], (0..3).map { |code| parser.parse([34, code].pack("CC").ljust(32, "\0"))[:request] }
  end

  test "keysyms next to the digits and letters are not taken for them" do
    mapper = RBGL::GUI::X11::KeyMapper

    assert_equal %i[zero nine a z a z], [0x30, 0x39, 0x41, 0x5A, 0x61, 0x7A].map { |keysym| mapper.key(keysym, fallback: 1) }
    assert_equal [1] * 4, [0x3A, 0x40, 0x7B, 0].map { |keysym| mapper.key(keysym, fallback: 1) }
  end

  test "Xauthority offers a cookie only to the host and display it belongs to" do
    authority = RBGL::GUI::X11::XAuthority
    find = ->(family, address, display, host) { authority.new(xauthority_entry(family, address, display, "cookie")).cookie_for(host: host, display_number: 0) }
    here = Socket.gethostname

    assert_equal ["cookie"] * 5, [find.call(authority::FAMILY_LOCAL, here.upcase, "0", nil), find.call(authority::FAMILY_LOCAL, "", "0", nil), find.call(authority::FAMILY_WILD, "", "", "127.0.0.1"),
                                  find.call(authority::FAMILY_WILD, "", "0", nil), find.call(authority::FAMILY_INTERNET, [127, 0, 0, 1].pack("C4"), "0", "127.0.0.1")]
    assert_equal [nil] * 5, [find.call(authority::FAMILY_LOCAL, "x-#{here}", "0", nil), find.call(authority::FAMILY_LOCAL, here, "1", nil), find.call(authority::FAMILY_LOCAL, here, "0", "127.0.0.1"),
                             find.call(authority::FAMILY_INTERNET, [127, 0, 0, 2].pack("C4"), "0", "127.0.0.1"), find.call(5, "", "0", "127.0.0.1")]
  end

  private

  def build_connection(socket: FakeSocket.new)
    connection = RBGL::GUI::X11::Connection.allocate
    connection.instance_variable_set(:@socket, socket)
    connection.instance_variable_set(:@transport, RBGL::GUI::X11::Transport.new(socket))
    connection.instance_variable_set(:@pending_events, [])
    connection.instance_variable_set(:@pending_replies, {})
    connection.instance_variable_set(:@sequence, 0)
    connection.instance_variable_set(:@default_screen, 0)
    connection.instance_variable_set(:@maximum_request_length, 65_535)
    connection.instance_variable_set(:@reply_timeout, 0.01)
    connection
  end

  def build_setup_data
    data = "\x00" * 112
    data[4, 4] = [0x1000].pack("V")
    data[8, 4] = [0x0FFF].pack("V")
    data[18, 2] = [65_535].pack("v")
    data.setbyte(20, 1)
    data.setbyte(21, 1)
    data.setbyte(26, 8)
    data.setbyte(27, 9)
    data[32, 8] = [24, 32, 32, 0, 0].pack("CCCCV")
    data[40, 4] = [10].pack("V")
    data[48, 4] = [0xFFFFFF].pack("V")
    data[52, 4] = [0x000000].pack("V")
    data[72, 4] = [20].pack("V")
    data.setbyte(78, 24)
    data.setbyte(79, 1)
    data.setbyte(80, 24)
    data[82, 2] = [1].pack("v")
    data[88, 4] = [20].pack("V")
    data.setbyte(92, 4)
    data[96, 4] = [0x00FF0000].pack("V")
    data[100, 4] = [0x0000FF00].pack("V")
    data[104, 4] = [0x000000FF].pack("V")
    data
  end

  def xauthority_field(value)
    [value.bytesize].pack("n") + value
  end

  def xauthority_entry(family, address, display, cookie)
    [family].pack("n") +
      xauthority_field(address) +
      xauthority_field(display) +
      xauthority_field(RBGL::GUI::X11::XAuthority::AUTH_NAME) +
      xauthority_field(cookie)
  end
end

class X11BackendTest < Test::Unit::TestCase
  test "present returns false when no window is available" do
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@window, nil)

    assert_false backend.present(RBGL::Engine::Framebuffer.new(1, 1))
  end

  test "present returns true after flushing image data" do
    backend = RBGL::GUI::X11::Backend.allocate
    framebuffer = RBGL::Engine::Framebuffer.new(2, 2)
    flushed = 0
    put_image_args = nil
    display = Object.new
    display.define_singleton_method(:root_depth) { 24 }
    display.define_singleton_method(:bits_per_pixel) { 32 }
    display.define_singleton_method(:scanline_pad) { 32 }
    display.define_singleton_method(:visual_class) { 4 }
    display.define_singleton_method(:red_mask) { 0x00FF0000 }
    display.define_singleton_method(:green_mask) { 0x0000FF00 }
    display.define_singleton_method(:blue_mask) { 0x000000FF }
    display.define_singleton_method(:image_byte_order) { :little }
    display.define_singleton_method(:put_image) { |**kwargs| put_image_args = kwargs }
    display.define_singleton_method(:flush) { flushed += 1 }

    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 9, gc: 12 })

    assert_true backend.present(framebuffer)
    assert_equal 1, flushed
    assert_equal 9, put_image_args[:drawable]
    assert_equal 12, put_image_args[:gc]
  end
end

class X11BackendTest < Test::Unit::TestCase
  class FakeDisplay
    attr_reader :create_window_calls, :change_property_calls, :wm_delete_window_calls, :map_calls, :create_gc_calls
    attr_reader :put_image_calls, :destroy_window_calls
    attr_reader :root_depth, :root, :root_visual, :black_pixel
    attr_reader :bits_per_pixel, :scanline_pad, :visual_class, :red_mask, :green_mask, :blue_mask
    attr_reader :image_byte_order

    def initialize
      @ids = [101, 202]
      @create_window_calls = []
      @change_property_calls = []
      @wm_delete_window_calls = []
      @map_calls = []
      @create_gc_calls = []
      @put_image_calls = []
      @destroy_window_calls = []
      @root_depth = 24
      @root = 1
      @root_visual = 2
      @black_pixel = 0
      @bits_per_pixel = 32
      @scanline_pad = 32
      @visual_class = 4
      @red_mask = 0x00FF0000
      @green_mask = 0x0000FF00
      @blue_mask = 0x000000FF
      @image_byte_order = :little
    end

    def generate_id
      @ids.shift
    end

    def create_window(**kwargs)
      @create_window_calls << kwargs
    end

    def change_property(*args, **kwargs)
      @change_property_calls << [args, kwargs]
    end

    def enable_wm_delete_window(window)
      @wm_delete_window_calls << window
    end

    def map_window(window)
      @map_calls << window
    end

    def flush
    end

    def create_gc(gc_id, drawable)
      @create_gc_calls << [gc_id, drawable]
    end

    def put_image(**kwargs)
      @put_image_calls << kwargs
    end

    def pending
      @events&.any? ? 1 : 0
    end

    def next_event
      @events.shift
    end

    def set_events(events)
      @events = events.dup
    end

    def destroy_window(window)
      @destroy_window_calls << window
    end

    def close
      @closed = true
    end

    def wm_delete_window_atom
      77
    end

    def wm_protocols_atom
      68
    end

    def key_for_keycode(keycode)
      { 65 => :escape, 66 => :a }.fetch(keycode, keycode)
    end
  end

  test "a closed window ignores everything" do
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@display, Object.new)

    assert_equal [false, false], [backend.present(RBGL::Engine::Framebuffer.new(1, 1)), backend.set_pixels("\0" * 4, 1, 1)]
    assert_equal [true, false, nil], [backend.should_close?, backend.fullscreen?, backend.clipboard_text]
    assert_nothing_raised do
      backend.fullscreen = true
      backend.cursor_visible = false
      backend.clipboard_text = "text"
    end
  end

  test "setup_window registers WM_DELETE_WINDOW protocol" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, nil)

    backend.send(:setup_window, 320, 240, "RBGL")

    assert_equal [101], display.wm_delete_window_calls
    assert_equal [[202, 101]], display.create_gc_calls
  end

  test "cursor_visible switches between one blank cursor and the default" do
    display = FakeDisplay.new
    cursors = []
    display.define_singleton_method(:create_blank_cursor) { |_window| generate_id }
    display.define_singleton_method(:define_cursor) { |window, cursor| cursors << [window, cursor] }
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 9, gc: 12 })

    [false, true, false].each { |value| backend.cursor_visible = value }

    assert_equal [[9, 101], [9, 0], [9, 101]], cursors
  end

  test "present uploads framebuffer bytes to X11" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    framebuffer = RBGL::Engine::Framebuffer.new(2, 2)
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, gc: 202 })

    backend.present(framebuffer)

    assert_equal 1, display.put_image_calls.size
    assert_equal :z_pixmap, display.put_image_calls.first[:format]
    assert_equal 101, display.put_image_calls.first[:drawable]
    assert_equal 202, display.put_image_calls.first[:gc]
  end

  test "set_pixels uploads raw RGBA bytes without building a framebuffer" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, gc: 202 })

    backend.set_pixels("\xFF\x80\x00\x40", 1, 1)

    upload = display.put_image_calls.first
    assert_equal [0, 128, 255, 64], upload[:data].bytes
    assert_equal 4, upload[:bytes_per_line]
  end

  test "poll_events converts X11 raw events to GUI events" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })
    display.set_events([
      { type: :key_press, keycode: 65 },
      { type: :button_press, x: 1, y: 2, button: 1 },
      { type: :motion_notify, x: 3, y: 4 },
      { type: :configure_notify, width: 320, height: 240 },
      { type: :focus_in },
      { type: :focus_out }
    ])

    events = backend.poll_events

    assert_equal [:key_press, :mouse_press, :mouse_move, :resize, :focus, :blur], events.map(&:type)
    assert_equal :escape, events.first.key
    assert_equal 65, events.first.keycode
  end

  test "poll_events reports wheel buttons as portable scroll events" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })
    display.set_events((1..7).flat_map do |button|
      [{ type: :button_press, x: 1, y: 2, button: button }, { type: :button_release, x: 1, y: 2, button: button }]
    end)

    events = backend.poll_events

    assert_equal (1..7).to_a, events.select { |event| event.type == :mouse_press }.map(&:button)
    %i[mouse_press mouse_release].each do |type|
      assert_equal [:left, :middle, :right, nil, nil, nil, nil], events.select { |event| event.type == type }.map(&:button_name)
    end
    assert_equal(
      [[0.0, 10.0], [0.0, -10.0], [10.0, 0.0], [-10.0, 0.0]],
      events.select { |event| event.type == :scroll }.map { |event| [event.dx, event.dy] }
    )
  end

  test "close destroys and clears the current window" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })

    backend.close

    assert_equal [101], display.destroy_window_calls
    assert_nil backend.instance_variable_get(:@window)
  end

  test "close closes the display when window destruction fails" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    display.define_singleton_method(:destroy_window) { |_window| raise "write failed" }
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })

    assert_raise(RuntimeError) { backend.close }

    assert_true display.instance_variable_get(:@closed)
    assert_nil backend.instance_variable_get(:@window)
  end

  test "convert_event handles key mouse and resize event kinds" do
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@display, FakeDisplay.new)

    events = [
      backend.send(:convert_event, type: :key_press, keycode: 65),
      backend.send(:convert_event, type: :key_release, keycode: 66),
      backend.send(:convert_event, type: :button_press, x: 1, y: 2, button: 1),
      backend.send(:convert_event, type: :button_release, x: 3, y: 4, button: 2),
      backend.send(:convert_event, type: :motion_notify, x: 5, y: 6),
      backend.send(:convert_event, type: :configure_notify, width: 320, height: 240)
    ]

    assert_equal [:key_press, :key_release, :mouse_press, :mouse_release, :mouse_move, :resize], events.map(&:type)
    assert_equal :escape, events[0].key
    assert_equal :a, events[1].key
  end

  test "input events name the held modifiers" do
    connection = X11ConnectionTest.allocate.send(:build_connection)
    packets = [[2, 65], [3, 65], [4, 1], [5, 1], [6, 0], [4, 5]].map.with_index do |(type, detail), index|
      [type, detail].pack("CC").ljust(28, "\0") + [[0x5D, 0, 2, 4, 64, 8][index]].pack("v") + "\0\0"
    end
    connection.instance_variable_set(:@transport, RBGL::GUI::X11::Transport.new(X11ConnectionTest::FakeSocket.new(*packets)))
    connection.instance_variable_set(:@keyboard_mapping, {})
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@display, connection)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })
    events = 6.times.flat_map { backend.poll_events }

    assert_equal %i[key_press key_release mouse_press mouse_release mouse_move mouse_press scroll], events.map(&:type)
    assert_equal [%i[shift control option command], [], [], [:control], [:command], [:option], [:option]], events.map(&:modifiers)
  end

  test "convert_event closes only matching wm delete messages" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })

    ignored = backend.send(
      :convert_event,
      type: :client_message,
      window: 101,
      message_type: 68,
      data32: [12]
    )
    event = backend.send(
      :convert_event,
      type: :client_message,
      window: 101,
      message_type: 68,
      data32: [77]
    )

    assert_nil ignored
    assert_equal :close, event.type
    assert_true backend.should_close?
  end

  test "convert_event ignores client messages with a different message type" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })

    event = backend.send(
      :convert_event,
      type: :client_message,
      window: 101,
      message_type: 12,
      data32: [77]
    )

    assert_nil event
    assert_false backend.should_close?
  end

  test "convert_event ignores client messages for other windows" do
    backend = RBGL::GUI::X11::Backend.allocate
    display = FakeDisplay.new
    backend.instance_variable_set(:@display, display)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })

    event = backend.send(
      :convert_event,
      type: :client_message,
      window: 202,
      message_type: 68,
      data32: [77]
    )

    assert_nil event
    assert_false backend.should_close?
  end

  test "wait_events sleeps until the server sends a complete event" do
    server, client = UNIXSocket.pair
    connection = RBGL::GUI::X11::Connection.allocate
    connection.instance_variable_set(:@transport, RBGL::GUI::X11::Transport.new(client))
    connection.instance_variable_set(:@pending_events, [])
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@display, connection)
    backend.instance_variable_set(:@window, { id: 101, should_close: false })
    motion = [6].pack("C").ljust(24, "\0") + [3, 4].pack("s<s<").ljust(8, "\0")
    exposure = [12].pack("C").ljust(32, "\0")

    assert_false backend.wait_events(0)
    server.write(motion.byteslice(0, 20))
    assert_false backend.wait_events(0.01)
    writer = Thread.new { sleep 0.05; server.write(motion.byteslice(20..)) }
    assert_true backend.wait_events
    assert_equal [:mouse_move], backend.poll_events.map(&:type)
    server.write(exposure)
    assert_true backend.wait_events
    assert_empty backend.poll_events
    server.close
    assert_raise(EOFError) { backend.wait_events }
  ensure
    writer&.join
    [server, client].compact.each(&:close)
  end
end
