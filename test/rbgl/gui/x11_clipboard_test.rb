# frozen_string_literal: true

require_relative "../../test_helper"
require "rbgl/gui/x11/backend"

class X11ClipboardTest < Test::Unit::TestCase
  # Keeps the atoms, properties, and selections of an X server. Every client owns the windows from its number times 0x1000.
  class FakeServer
    Client = Struct.new(:number, :socket, :sequence)

    attr_reader :requests

    def initialize
      @atoms = { "ATOM" => 4 }
      @next_atom = 300
      @properties = {}
      @owners = {}
      @requests = []
      @clients = []
      @lock = Mutex.new
      @threads = []
    end

    def connect
      server_socket, socket = UNIXSocket.pair
      client = Client.new(@clients.size + 1, server_socket, 0)
      @clients << client
      @threads << Thread.new { serve(client) }
      socket
    end

    def close
      @clients.each { |client| client.socket.close unless client.socket.closed? }
      @threads.each(&:join)
    end

    def send_event(window, *event)
      client = @clients[(window / 0x1000) - 1]
      event = event.pack("CCvV*").ljust(32, "\0")
      event[2, 2] = [client.sequence].pack("v")
      client.socket.write(event)
    end

    private

    def serve(client)
      loop do
        opcode, extra, length = client.socket.readpartial(4).unpack("CCv")
        data = client.socket.read((length * 4) - 4).to_s
        client.sequence += 1
        @lock.synchronize do
          @requests << [opcode, length]
          handle(client, opcode, extra, data)
        end
      end
    rescue IOError, SystemCallError
      nil
    end

    def handle(client, opcode, extra, data)
      case opcode
      when 16
        name = data.byteslice(4, data.unpack1("v"))
        reply(client, 0, [@atoms[name] ||= (@next_atom += 1)])
      when 18 then change_property(client, extra, data)
      when 20 then get_property(client, extra, *data.unpack("V5"))
      when 22 then own_selection(*data.unpack("V3"))
      when 23 then reply(client, 0, [@owners.fetch(data.unpack1("V"), 0)])
      when 24 then convert_selection(*data.unpack("V5"))
      when 25
        window = data.unpack1("V")
        gone?(window) ? error(client, window, opcode) : send_event(window, *data.byteslice(8, 32).unpack("CCvV7"))
      when 43 then reply(client, 0, [])
      end
    end

    def gone?(window) = window >= 0x9000

    def change_property(client, mode, data)
      window, property, type, format, length = data.unpack("VVVCx3V")
      return error(client, window, 18) if gone?(window)

      bytes = data.byteslice(20, length * format / 8)
      bytes = @properties.fetch([window, property]).last + bytes if mode == 2
      @properties[[window, property]] = [type, format, bytes]
      send_event(window, 28, 0, 0, window, property, 0, 0)
    end

    def get_property(client, delete, window, property, *)
      type, format, bytes = @properties[[window, property]] || [0, 0, ""]
      reply(client, format, [type, 0, format.zero? ? 0 : bytes.bytesize * 8 / format], bytes)
      return if delete.zero? || format.zero?

      @properties.delete([window, property])
      send_event(window, 28, 0, 0, window, property, 0, 1)
    end

    def own_selection(window, selection, _time)
      previous = @owners[selection]
      @owners[selection] = window
      send_event(previous, 29, 0, 0, 0, previous, selection) if previous && previous != window
    end

    def convert_selection(requestor, selection, target, property, time)
      owner = @owners[selection]
      return send_event(requestor, 31, 0, 0, time, requestor, selection, target, 0) unless owner

      send_event(owner, 30, 0, 0, time, owner, requestor, selection, target, property)
    end

    def reply(client, format, words, bytes = "")
      padding = "\0" * (-bytes.bytesize % 4)
      header = [1, format, client.sequence & 0xFFFF, (bytes.bytesize + padding.bytesize) / 4, *words].pack("CCvVV*")
      client.socket.write(header.ljust(32, "\0") + bytes + padding)
    end

    def error(client, window, opcode)
      client.socket.write([0, 3, client.sequence & 0xFFFF, window, 0, opcode].pack("CCvVvC").ljust(32, "\0"))
    end
  end

  setup do
    @server = FakeServer.new
    @windows = []
  end

  teardown do
    @windows.each { |window| connection_of(window).close }
    @server.close
  end

  test "windows of two programs exchange text" do
    editor = open_window
    viewer = open_window

    assert_true viewer.clipboard_available?
    assert_nil viewer.clipboard_text
    copy(editor, "日本語 text")
    assert_equal "日本語 text", editor.clipboard_text
    assert_equal "日本語 text", answering(editor) { viewer.clipboard_text }

    copy(viewer, "")
    assert_equal "", viewer.clipboard_text
    assert_equal "", answering(viewer) { editor.clipboard_text }

    copy(editor, "again")
    assert_empty editor.poll_events_raw
    assert_equal "again", answering(editor) { viewer.clipboard_text }
  end

  test "a text that is longer than one request arrives completely" do
    editor = open_window(maximum_request_length: 64)
    viewer = open_window
    text = "あいうえお" * 100
    copy(editor, text)

    assert_equal text, answering(editor) { viewer.clipboard_text }
    assert_operator @server.requests.count { |opcode, _length| opcode == 18 }, :>, 5
    assert_operator @server.requests.map(&:last).max, :<=, 64
  end

  test "reads a text that another program sends in parts" do
    viewer = open_window
    owner = open_window
    connection = connection_of(owner)
    own_clipboard(connection)
    sender = Thread.new do
      request = connection.wait_for_event(2) { |event| event[:type] == :selection_request }
      send_part = lambda do |type, data, format|
        connection.replace_property(request[:requestor], request[:property], type, data, format: format)
        connection.flush
      end
      send_part.call(:incr, [6], 32)
      connection.send_selection_notify(request, request[:property])
      ["あ".b[0, 2], "あ".b[2, 1] + "abc", ""].each do |part|
        sleep 0.02
        send_part.call(:utf8_string, part, 8)
      end
    end

    assert_equal "あabc", viewer.clipboard_text
  ensure
    sender&.join
  end

  test "keeps other events while it waits, and gives up on a program that does not answer" do
    viewer = open_window
    owner = open_window
    own_clipboard(connection_of(owner))
    @server.send_event(0x1000, 9, 0, 0)

    assert_nil viewer.clipboard_text
    assert_equal [:focus], viewer.poll_events_raw.map { |event| event[:type] }
  end

  test "a program that vanished or asks for a picture does no harm" do
    editor = open_window
    copy(editor, "text")
    clipboard, utf8, picture = [:clipboard, :utf8_string, "image/png"].map { |name| connection_of(editor).atom(name) }

    [[0x9000, utf8], [0x9000, picture]].each { |requestor, target| @server.send_event(0x1000, 30, 0, 0, 0, 0x1000, requestor, clipboard, target, 0) }
    2.times { assert_empty editor.poll_events_raw }
    assert_raise(RBGL::GUI::BackendUnavailable) do
      connection_of(editor).change_property(0x9000, :utf8_string, :utf8_string, "")
      connection_of(editor).fullscreen?(0x1000)
    end
  end

  test "offers its formats to a program that asks for them" do
    editor = open_window
    other = connection_of(open_window)
    copy(editor, "text")
    other.convert_selection(0x2000, :clipboard, :targets, :answer)
    answering(editor) { other.wait_for_event(2) { |event| event[:type] == :selection_notify } }

    assert_equal %i[targets utf8_string utf8_text].map { |name| other.atom(name) }, other.get_atoms(0x2000, :answer)
  end

  test "rejects a text that is not valid UTF-8" do
    editor = open_window

    assert_raise(ArgumentError) { editor.clipboard_text = "\xFF" }
    assert_nil editor.clipboard_text
  end

  test "windows on a real X server exchange text" do
    omit "Xvfb is not installed" unless system("which", "Xvfb", out: File::NULL, err: File::NULL)

    text = "日本語 " * 100_000
    with_xvfb do |environment|
      editor, viewer = Array.new(2) do
        backend = RBGL::GUI::X11::Backend.new(8, 8, "Clipboard", env: environment)
        RBGL::GUI::Window.new(width: 8, height: 8, backend: backend)
      end
      assert_nil viewer.clipboard_text
      copy(editor, text)
      assert_equal text, answering(editor) { viewer.clipboard_text }
      copy(viewer, "short")
      assert_equal "short", viewer.clipboard_text
      assert_equal "short", answering(viewer) { editor.clipboard_text }
    ensure
      [editor, viewer].compact.each(&:close)
    end
  end

  private

  def with_xvfb
    reader, writer = IO.pipe
    server = Process.spawn("Xvfb", "-displayfd", "3", "-screen", "0", "64x64x24", 3 => writer, out: File::NULL, err: File::NULL)
    writer.close
    yield({ "DISPLAY" => ":#{reader.gets.to_i}" })
  ensure
    if server
      Process.kill(:TERM, server)
      Process.wait(server)
    end
    [reader, writer].compact.each(&:close)
  end

  def open_window(maximum_request_length: 65_535)
    socket = @server.connect
    connection = RBGL::GUI::X11::Connection.allocate
    { :@transport => RBGL::GUI::X11::Transport.new(socket), :@pending_events => [], :@pending_replies => {}, :@sequence => 0,
      :@reply_timeout => 5.0, :@maximum_request_length => maximum_request_length, :@keyboard_mapping => {} }.each do |name, value|
      connection.instance_variable_set(name, value)
    end
    backend = RBGL::GUI::X11::Backend.allocate
    backend.instance_variable_set(:@display, connection)
    backend.instance_variable_set(:@window, { id: (@windows.size + 1) * 0x1000, should_close: false })
    @windows << backend
    RBGL::GUI::Window.new(width: 1, height: 1, backend: backend)
  end

  def connection_of(window)
    backend = window.respond_to?(:backend) ? window.backend : window
    backend.instance_variable_get(:@display)
  end

  # The server reads every connection on its own, so another one could ask before the server knows the new owner.
  # An answer to the owner shows that it does.
  def copy(window, text)
    window.clipboard_text = text
    connection_of(window).selection_owner(:clipboard)
  end

  def own_clipboard(connection)
    connection.set_selection_owner(0x2000, :clipboard)
    connection.selection_owner(:clipboard)
  end

  # The owner of the clipboard answers from its event loop.
  def answering(window)
    result = nil
    reader = Thread.new { result = yield }
    window.poll_events_raw && sleep(0.001) until reader.join(0)
    result
  end
end
