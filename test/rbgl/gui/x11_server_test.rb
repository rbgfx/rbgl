# frozen_string_literal: true

require_relative "../../test_helper"
require "socket"
require "tmpdir"
require "rbgl/gui/x11/backend"

# Talks to a small server that speaks the X11 protocol, from the first byte of the connection to the last.
class X11ServerTest < Test::Unit::TestCase
  class Server
    ROOT, VISUAL, BLACK, ID_BASE = 0x200, 0x21, 0x000001, 0x400000

    attr_reader :requests, :authorization, :atoms

    def initialize(refusal: nil, hang_up: false, events: ->(_server) { [] })
      @listener = TCPServer.new("127.0.0.1", 0)
      @requests = []
      @atoms = Hash.new { |ids, name| ids[name] = 100 + ids.length }
      @thread = Thread.new do
        @socket = @listener.accept
        authorize
        next @socket.close if hang_up
        next refuse(refusal) if refusal

        @socket.write([1, 0, 11, 0, setup.bytesize / 4].pack("CCvvv") + setup)
        answer(events)
      end
    end

    def number = @listener.addr[1] - 6000

    def display = "127.0.0.1:#{number}.1"

    # The opcode, the second byte, and the data of all requests except those for the numbers of names.
    def finish
      @thread.join(5) or raise "The client did not close the connection"
      @requests.reject { |opcode, _, _| opcode == 16 }
    ensure
      @thread.kill
      @listener.close
      @socket&.close
    end

    private

    def authorize
      order, _, major, minor, name, data = @socket.read(12).unpack("aCvvvv")
      raise "Unknown client" unless [order, major, minor] == ["l", 11, 0]

      @authorization = [name, data].map { |length| @socket.read((length + 3) / 4 * 4)[0, length] }
    end

    def refuse(reason)
      padded = reason.ljust((reason.bytesize + 3) / 4 * 4, "\0")
      @socket.write([0, reason.bytesize, 11, 0, padded.bytesize / 4].pack("CCvvv") + padded)
      @socket.read
    end

    def answer(events)
      while (header = @socket.read(4))
        opcode, extra, length = header.unpack("CCv")
        data = @socket.read((length - 1) * 4)
        @requests << [opcode, extra, data]
        case opcode
        when 16 then reply(0, [@atoms[data[4, data.unpack1("v")]]])
        when 20 then reply(32, [4, 0, 1], [@atoms["_NET_WM_STATE_FULLSCREEN"]])
        when 101 then reply(2, [], [0x71, 0x51, 0, 0x77])
        when 72 then @socket.write(events.call(self).join) if @requests.count { |request| request[0] == 72 } == 2
        end
      end
    end

    def reply(extra, values, rest = [])
      @socket.write([1, extra, @requests.length, rest.length, *values].pack("CCvVV*").ljust(32, "\0") + rest.pack("V*"))
    end

    def setup
      screen = lambda do |root, black, visual|
        [root, 0, 0xFFFFFF, black, 0, 640, 480, 0, 0, 0, 0, visual, 0, 0, 24, 2].pack("V5v6VCCCC") +
          [1, 0, 0, 0].pack("CCvV") +
          [24, 0, 2, 0].pack("CCvV") +
          [0x20, 5, 8, 256, 1, 2, 3, 0].pack("VCCvV4") +
          [VISUAL, 4, 8, 256, 0xFF0000, 0xFF00, 0xFF, 0].pack("VCCvV4")
      end
      [0, ID_BASE, 0x1FFFFF, 0, 3, 10, 2, 2, 0, 0, 32, 32, 24, 25, 0].pack("V4vvC8V") + "abc\0" +
        [1, 1, 32].pack("CCCx5") + [24, 32, 32].pack("CCCx5") +
        screen.call(0x100, 0, 0x20) + screen.call(ROOT, BLACK, VISUAL)
    end
  end

  test "a window lives from the connection to its close" do
    window = Server::ID_BASE
    pointer = ->(type, detail, x, y, state) { [type, detail, 0, 0, 0, window, 0, 0, 0, x, y, state].pack("CCvV4s<s<s<s<v").ljust(32, "\0") }
    server = Server.new(events: lambda { |x|
      [pointer.call(2, 24, 0, 0, 0), pointer.call(3, 25, 0, 0, 1), pointer.call(4, 1, 3, -2, 0), pointer.call(5, 1, 3, -2, 0), pointer.call(4, 5, 0, 0, 0),
       pointer.call(6, 0, 1, 2, 4), [9].pack("Cx31"), [10].pack("Cx31"), [22, 0, 0, window, window, 0, 0, 0, 8, 6].pack("CCvV3s<s<vv").ljust(32, "\0"),
       [33, 32, 0, window, x.atoms["WM_PROTOCOLS"], x.atoms["WM_DELETE_WINDOW"]].pack("CCvV3").ljust(32, "\0")]
    })
    backend = RBGL::GUI::X11::Backend.new(4, 2, "fake", env: { "DISPLAY" => server.display })
    framebuffer = RBGL::Engine::Framebuffer.new(4, 2)
    framebuffer.set_pixel(1, 0, Larb::Color.new(1, 0.6, 0.2, 1))
    presented = backend.present(framebuffer)
    events = []
    events.concat(backend.poll_events) while !backend.should_close? && backend.wait_events(5)
    backend.cursor_visible = false
    backend.cursor_visible = true
    backend.fullscreen = true
    fullscreen = backend.fullscreen?
    backend.close
    requests = server.finish

    assert_equal [true, true, true], [presented, fullscreen, backend.should_close?]
    assert_equal ["", ""], server.authorization
    assert_equal [
      [:key_press, { key: :q, keycode: 24, modifiers: [] }], [:key_release, { key: :w, keycode: 25, modifiers: [:shift] }],
      [:mouse_press, { x: 3, y: -2, button: 1, button_name: :left, modifiers: [] }], [:mouse_release, { x: 3, y: -2, button: 1, button_name: :left, modifiers: [] }],
      [:mouse_press, { x: 0, y: 0, button: 5, button_name: nil, modifiers: [] }], [:scroll, { dx: 0.0, dy: -10.0, modifiers: [] }],
      [:mouse_move, { x: 1, y: 2, modifiers: [:control] }], [:focus, {}], [:blur, {}], [:resize, { width: 8, height: 6 }], [:close, {}]
    ], (events.map { |event| [event.type, event.data] })
    names = server.atoms.invert
    expected = [
      [101, 0, [24, 2, 0].pack("CCv")],
      [1, 24, [window, Server::ROOT, 0, 0, 4, 2, 0, 1, Server::VISUAL, 0x802, Server::BLACK, 0x62804F].pack("VVs<s<v4V4")],
      [18, 0, [window, 39, 31, 8, 4, "fake"].pack("V3Cx3Va4")],
      [18, 0, [window, server.atoms["WM_PROTOCOLS"], 4, 32, 1, server.atoms["WM_DELETE_WINDOW"]].pack("V3Cx3VV")],
      [8, 0, [window].pack("V")],
      [55, 0, [window + 1, window, 0].pack("V3")],
      [72, 2, [window, window + 1, 4, 1, 0, 0, 0, 24].pack("VVvvs<s<CCx2")],
      [72, 2, [window, window + 1, 4, 1, 0, 1, 0, 24].pack("VVvvs<s<CCx2")],
      [53, 1, [window + 2, window, 1, 1].pack("VVvv")],
      [55, 0, [window + 3, window + 2, 0].pack("V3")],
      [70, 0, [window + 2, window + 3, 0, 0, 1, 1].pack("VVs<s<vv")],
      [93, 0, [window + 4, window + 2, window + 2].pack("V3x16")],
      [60, 0, [window + 3].pack("V")],
      [54, 0, [window + 2].pack("V")],
      [2, 0, [window, 0x4000, window + 4].pack("V3")],
      [2, 0, [window, 0x4000, 0].pack("V3")],
      [25, 0, [Server::ROOT, 0x180000, 33, 32, 0, window, names.key("_NET_WM_STATE"), 1, names.key("_NET_WM_STATE_FULLSCREEN"), 0, 1, 0].pack("VVCCvV7")],
      [20, 0, [window, names.key("_NET_WM_STATE"), 4, 0, 0x1FFFFFFF].pack("V5")],
      [4, 0, [window].pack("V")]
    ]
    pictures, others = requests.partition { |opcode, _, _| opcode == 72 }
    assert_equal expected.reject { |opcode, _, _| opcode == 72 }, others
    assert_equal expected.select { |opcode, _, _| opcode == 72 }, (pictures.map { |opcode, extra, data| [opcode, extra, data[0, 20]] })
    assert_equal [[0, 0xFF9933, 0, 0], [0, 0, 0, 0]], (pictures.map { |_, _, data| data[20..].unpack("V*").map { |pixel| pixel & 0xFFFFFF } })
  end

  test "the cookie of the display opens the connection" do
    Dir.mktmpdir do |dir|
      server = Server.new
      field = ->(value) { [value.bytesize].pack("n") + value }
      File.binwrite("#{dir}/authority", [0xFFFF].pack("n") + ["", server.number.to_s, "MIT-MAGIC-COOKIE-1", "0123456789abcdef"].map(&field).join)
      RBGL::GUI::X11::Connection.new(server.display, env: { "XAUTHORITY" => "#{dir}/authority" }).close
      server.finish

      assert_equal %w[MIT-MAGIC-COOKIE-1 0123456789abcdef], server.authorization
    end
  end

  test "a refused connection names the reason of the server" do
    { "No protocol specified\n" => "X11 connection failed: No protocol specified\n", "" => "X11 connection failed" }.each do |reason, message|
      server = Server.new(refusal: reason)
      error = assert_raise(RBGL::GUI::BackendUnavailable) { RBGL::GUI::X11::Backend.new(4, 2, env: { "DISPLAY" => server.display }) }
      server.finish

      assert_equal message, error.message
    end
    server = Server.new(hang_up: true)
    assert_raise_kind_of(RBGL::GUI::BackendUnavailable) { RBGL::GUI::X11::Backend.new(4, 2, env: { "DISPLAY" => server.display }) }
    server.finish
  end
end
