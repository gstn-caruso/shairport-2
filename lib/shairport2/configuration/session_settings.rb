require_relative "configuration_values"

module Shairport2
  ResendSettings = Data.define(:first_check_seconds, :check_interval_seconds, :last_check_seconds) do
    def self.from(configuration, diagnostics)
      first = ConfigurationValues.general_interval(configuration, "resend_control_first_check_time", diagnostics, default: 0.10, maximum: 3.0)
      interval = ConfigurationValues.general_interval(configuration, "resend_control_check_interval_time", diagnostics, default: 0.25, maximum: 3.0)
      last = ConfigurationValues.general_interval(configuration, "resend_control_last_check_time", diagnostics, default: 0.10, maximum: 3.0)
      new(first_check_seconds: first, check_interval_seconds: interval, last_check_seconds: last)
    end
  end

  SessionHooks = Data.define(:before_play, :after_play, :before_active, :after_active, :volume_change,
                             :unfixable_error, :wait_for_completion, :start_returns_output)

  SessionSettings = Data.define(:active_state_timeout_seconds, :allow_session_interruption,
                                :timeout_seconds, :timeout_disabled, :hooks, :resend) do
    def self.from(configuration, diagnostics, volume_hook:, resend:)
      before_play = read_hook(configuration, "run_this_before_play_begins", diagnostics)
      after_play = read_hook(configuration, "run_this_after_play_ends", diagnostics)
      before_active = read_hook(configuration, "run_this_before_entering_active_state", diagnostics)
      after_active = read_hook(configuration, "run_this_after_exiting_active_state", diagnostics)
      active_timeout = read_active_timeout(configuration, diagnostics)
      unfixable = read_hook(configuration, "run_this_if_an_unfixable_error_is_detected", diagnostics)
      wait_for_completion = read_wait_for_completion(configuration, diagnostics)
      start_returns_output = read_flag(configuration, "before_play_begins_returns_output", diagnostics)
      allow_interruption = read_flag(configuration, "allow_session_interruption", diagnostics, label: "allow_interruption")
      timeout, timeout_disabled = read_timeout(configuration, diagnostics)

      hooks = SessionHooks.new(before_play: before_play, after_play: after_play, before_active: before_active,
                               after_active: after_active, volume_change: volume_hook, unfixable_error: unfixable,
                               wait_for_completion: wait_for_completion, start_returns_output: start_returns_output)
      new(active_state_timeout_seconds: active_timeout, allow_session_interruption: allow_interruption,
          timeout_seconds: timeout, timeout_disabled: timeout_disabled, hooks: hooks, resend: resend)
    end

    def self.read_hook(configuration, name, diagnostics)
      ConfigurationValues.non_empty_string(configuration, "sessioncontrol.#{name}", diagnostics)
    end

    def self.read_active_timeout(configuration, diagnostics)
      default = 10.0
      value = configuration.lookup("sessioncontrol.active_state_timeout")&.value&.to_f || default
      if value < 0.0
        diagnostics.warning("Invalid value \"#{format('%f', value).downcase}\" for \"active_state_timeout\". It must be positive. " \
                            "The default of #{format('%f', default)} will be used instead.")
        return default
      end
      value
    end

    def self.read_wait_for_completion(configuration, diagnostics)
      value = configuration.lookup("sessioncontrol.wait_for_completion")&.value || "no"
      case value.downcase
      when "yes" then true
      when "no" then false
      else
        diagnostics.warning("Invalid \"wait_for_completion\" option choice \"#{value}\". It should be " \
                            "\"yes\" or \"no\". It is set to \"no\".")
        false
      end
    end

    def self.read_flag(configuration, name, diagnostics, label: name)
      value = configuration.lookup("sessioncontrol.#{name}")&.value || "no"
      ConfigurationValues.yes_no(value, diagnostics) do
        "Invalid \"#{label}\" option choice \"#{value}\". It should be \"yes\" or \"no\""
      end
    end

    def self.read_timeout(configuration, diagnostics)
      default = 60
      value = configuration.lookup("sessioncontrol.session_timeout")&.value&.truncate || default
      return [default, true] if value.zero?

      if value < 60
        diagnostics.warning("Invalid value \"#{value}\" for \"session_timeout\". It must be 0 (i.e. no timeout) or at " \
                            "least 60. The default of #{default} will be used instead.")
        return [default, false]
      end
      [value, false]
    end

    private_class_method :read_hook, :read_active_timeout, :read_wait_for_completion, :read_flag, :read_timeout
  end
end
