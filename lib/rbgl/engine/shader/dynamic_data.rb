# frozen_string_literal: true

module RBGL
  module Engine
    class DynamicData
      ACCESSOR_NAME = /\A([a-z_]\w*)(=)?\z/
      READERS = {} # rubocop:disable Style/MutableConstant
      private_constant :ACCESSOR_NAME, :READERS

      def initialize(data = nil)
        @data = {}
        data&.to_h&.each { |key, value| self[key] = value }
      end

      def method_missing(name, *args)
        if args.empty? && @data.key?(name)
          define_accessor(name)
          @data[name]
        elsif (writer = writer_key(name))
          define_accessor(name)
          self[writer] = args.first
        elsif args.empty?
          names = @data.empty? ? "nothing" : @data.keys.join(", ")
          raise NoMethodError.new("#{self.class.name[/\w+\z/]} has no '#{name}'; it has #{names}", name, receiver: self)
        else
          super
        end
      end

      def respond_to?(name, include_all = false)
        return @data.key?(name.to_sym) if READERS.key?(name.to_sym)

        super
      end

      def respond_to_missing?(name, include_private = false)
        @data.key?(name) || !writer_key(name).nil? || super
      end

      def [](key)
        @data[key.is_a?(Symbol) ? key : normalize_key(key)]
      end

      def []=(key, value)
        @data[key.is_a?(Symbol) ? key : normalize_key(key)] = value
      end

      def to_h
        @data.dup
      end

      def keys
        @data.keys
      end

      def clear
        @data.clear
        self
      end

      private

      # method_missing costs more than the lookup, so only the first use of a name goes through it.
      def define_accessor(name)
        match = ACCESSOR_NAME.match(name)
        return if match.nil? || DynamicData.private_method_defined?(name)

        key = match[1]
        if match[2]
          DynamicData.class_eval("def #{key}=(value); @data[:#{key}] = value; end", __FILE__, __LINE__)
        else
          READERS[name] = true
          DynamicData.class_eval("def #{key} = @data.fetch(:#{key}) { method_missing(:#{key}) }", __FILE__, __LINE__)
        end
      end

      def normalize_key(key)
        key.to_s.chomp("=").to_sym
      end

      def writer_key(name)
        text = name.to_s
        text.chomp("=").to_sym if text.end_with?("=")
      end
    end

    class ShaderIO < DynamicData
    end

    class Uniforms < DynamicData
      def merge(other)
        Uniforms.new(@data.merge(other.to_h))
      end
    end
  end
end
