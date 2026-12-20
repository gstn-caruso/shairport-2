module Shairport2
  StartupOptions = Data.define(:operation, :configuration_path) do
    def self.parse(arguments)
      return new(operation: :version, configuration_path: nil) if arguments == ["--version"]

      remaining = arguments.dup
      operation = :receive
      configuration_path = nil

      until remaining.empty?
        argument = remaining.shift
        if argument == "--check-config" && operation == :receive
          operation = :check_configuration
        elsif argument == "--config" && configuration_path.nil?
          path = remaining.shift
          if path.nil? || path.empty? || path.start_with?("--")
            raise ArgumentError, "--config requires a file path"
          end

          configuration_path = path.dup.freeze
        else
          raise ArgumentError, "Invalid or repeated argument: #{argument}"
        end
      end

      new(operation: operation, configuration_path: configuration_path)
    end
  end
end
