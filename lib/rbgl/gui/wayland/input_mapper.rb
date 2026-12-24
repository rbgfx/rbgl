# frozen_string_literal: true

module RBGL
  module GUI
    module Wayland
      module InputMapper
        KEY_NAMES = {
          1 => :escape,
          12 => :minus,
          13 => :equal,
          14 => :backspace,
          15 => :tab,
          26 => :left_bracket,
          27 => :right_bracket,
          28 => :enter,
          29 => :left_control,
          39 => :semicolon,
          40 => :quote,
          41 => :grave,
          42 => :left_shift,
          43 => :backslash,
          51 => :comma,
          52 => :period,
          53 => :slash,
          54 => :right_shift,
          55 => :keypad_multiply,
          56 => :left_alt,
          57 => :space,
          58 => :caps_lock,
          74 => :keypad_minus,
          78 => :keypad_plus,
          82 => :keypad_zero,
          83 => :keypad_decimal,
          87 => :f11,
          88 => :f12,
          89 => :underscore,
          93 => :kana,
          96 => :keypad_enter,
          97 => :right_control,
          98 => :keypad_divide,
          100 => :right_alt,
          102 => :home,
          103 => :up,
          104 => :page_up,
          105 => :left,
          106 => :right,
          107 => :end,
          108 => :down,
          109 => :page_down,
          110 => :insert,
          111 => :delete,
          113 => :mute,
          114 => :volume_down,
          115 => :volume_up,
          117 => :keypad_equal,
          121 => :keypad_comma,
          124 => :yen,
          125 => :left_meta,
          126 => :right_meta,
          127 => :menu,
          138 => :help
        }.merge(
          (2..10).zip(%i[one two three four five six seven eight nine]).to_h,
          { 11 => :zero },
          (16..25).zip(%i[q w e r t y u i o p]).to_h,
          (30..38).zip(%i[a s d f g h j k l]).to_h,
          (44..50).zip(%i[z x c v b n m]).to_h,
          (71..73).zip(%i[keypad_seven keypad_eight keypad_nine]).to_h,
          (75..77).zip(%i[keypad_four keypad_five keypad_six]).to_h,
          (79..81).zip(%i[keypad_one keypad_two keypad_three]).to_h,
          (183..190).zip(%i[f13 f14 f15 f16 f17 f18 f19 f20]).to_h,
          (59..68).zip(%i[f1 f2 f3 f4 f5 f6 f7 f8 f9 f10]).to_h
        ).freeze

        POINTER_BUTTONS = {
          0x110 => 1,
          0x111 => 3,
          0x112 => 2
        }.freeze

        module_function

        def key(code)
          KEY_NAMES.fetch(code, code)
        end

        def button(code)
          POINTER_BUTTONS.fetch(code, code)
        end
      end
    end
  end
end
