# frozen_string_literal: true

module RBGL
  module GUI
    module X11
      module KeyMapper
        DIGIT_NAMES = %i[zero one two three four five six seven eight nine].freeze
        KEYPAD_DIGITS = DIGIT_NAMES.map { |name| :"keypad_#{name}" }.freeze

        SPECIAL_KEYSYMS = {
          0xFF08 => :backspace,
          0xFF09 => :tab,
          0xFF0D => :enter,
          0xFF1B => :escape,
          0xFF50 => :home,
          0xFF51 => :left,
          0xFF52 => :up,
          0xFF53 => :right,
          0xFF54 => :down,
          0xFF55 => :page_up,
          0xFF56 => :page_down,
          0xFF57 => :end,
          0xFF63 => :insert,
          0xFFFF => :delete,
          0xFFE1 => :left_shift,
          0xFFE2 => :right_shift,
          0xFFE3 => :left_control,
          0xFFE4 => :right_control,
          0xFFE7 => :left_meta,
          0xFFE8 => :right_meta,
          0xFFE9 => :left_alt,
          0xFFEA => :right_alt,
          0xFFEB => :left_meta,
          0xFFEC => :right_meta,
          0xFE03 => :right_alt,
          0xFFE5 => :caps_lock,
          0xFF67 => :menu,
          0xFF6A => :help,
          0xFF27 => :kana,
          0xFF30 => :eisu,
          0xFF8D => :keypad_enter,
          0xFFAA => :keypad_multiply,
          0xFFAB => :keypad_plus,
          0xFFAC => :keypad_comma,
          0xFFAD => :keypad_minus,
          0xFFAE => :keypad_decimal,
          0xFFAF => :keypad_divide,
          0xFFBD => :keypad_equal,
          0x1008FF11 => :volume_down,
          0x1008FF12 => :mute,
          0x1008FF13 => :volume_up,
          0x27 => :quote,
          0x2C => :comma,
          0x2D => :minus,
          0x2E => :period,
          0x2F => :slash,
          0x3B => :semicolon,
          0x3D => :equal,
          0x5B => :left_bracket,
          0x5C => :backslash,
          0x5D => :right_bracket,
          0x5F => :underscore,
          0x60 => :grave,
          0xA5 => :yen,
          0xA7 => :section
        }.merge(
          (0xFFBE..0xFFD1).zip((1..20).map { |number| :"f#{number}" }).to_h,
          (0xFFB0..0xFFB9).zip(KEYPAD_DIGITS).to_h,
          # The keypad keys without Num Lock, in the order of the keysyms.
          (0xFF95..0xFF9F).zip(KEYPAD_DIGITS.values_at(7, 4, 8, 6, 2, 9, 3, 1, 5, 0) + [:keypad_decimal]).to_h
        ).freeze

        module_function

        def key(keysym, fallback:)
          return fallback if keysym.nil? || keysym.zero?
          return SPECIAL_KEYSYMS[keysym] if SPECIAL_KEYSYMS.key?(keysym)
          return :space if keysym == 0x20
          return DIGIT_NAMES[keysym - 0x30] if keysym.between?(0x30, 0x39)
          return keysym.chr.downcase.to_sym if keysym.between?(0x41, 0x5A) || keysym.between?(0x61, 0x7A)

          fallback
        end
      end
    end
  end
end
