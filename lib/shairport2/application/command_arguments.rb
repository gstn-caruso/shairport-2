module Shairport2
  module CommandArguments
    SPACE = [9, 10, 11, 12, 13, 32].freeze
    QUOTES = [34, 39].freeze
    ESCAPE = 92

    def self.parse(command)
      arguments = []
      word = +"".b
      quote = nil
      position = 0
      while position < command.bytesize
        byte = command.getbyte(position)
        if byte == ESCAPE
          position += 1
          escaped = command.getbyte(position)
          raise ArgumentError, "Dangling command escape" unless escaped

          word << ESCAPE if quote && escaped != quote
          word << escaped
        elsif quote
          quote == byte ? quote = nil : word << byte
        elsif QUOTES.include?(byte)
          quote = byte
        elsif SPACE.include?(byte)
          unless word.empty?
            arguments << word
            word = +"".b
          end
        else
          word << byte
        end
        position += 1
      end
      arguments << word unless word.empty?
      raise ArgumentError, "Missing command executable" if arguments.empty?

      arguments
    end
  end
end
