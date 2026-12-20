require "minitest/autorun"
require "stringio"
require "shairport2"

class ReceiverApplicationTest < Minitest::Test
  Resource = Struct.new(:name, :events) do
    def close
      events << [:close, name]
    end
  end

  def test_runtime_uses_started_clock_and_output_and_releases_them_in_reverse_order
    events = []
    clock = Resource.new(:clock, events)
    output = Resource.new(:audio, events)
    application = Shairport2::ReceiverApplication.new(
      clock_factory: ->(_settings) { events << [:start, :clock]; clock },
      aac_supported: -> { events << [:check, :aac]; true },
      output_factory: ->(_settings) { events << [:start, :audio]; output },
      runtime: ->(settings, clock:, output:) { events << [:run, settings, clock, output]; 0 }
    )
    settings = Object.new

    assert_equal 0, application.run(settings)
    assert_equal [[:start, :clock], [:check, :aac], [:start, :audio], [:run, settings, clock, output],
                  [:close, :audio], [:close, :clock]], events
  end

  def test_missing_aac_capability_reports_failure_and_releases_clock_without_opening_output
    events = []
    stderr = StringIO.new
    application = Shairport2::ReceiverApplication.new(
      clock_factory: ->(_settings) { Resource.new(:clock, events) },
      aac_supported: -> { false }, output_factory: ->(_settings) { flunk "unexpected output initialization" },
      stderr: stderr, runtime: ->(*) { flunk "unexpected runtime" }
    )

    assert_equal 1, application.run(Object.new)
    assert_equal [:close, :clock], events.first
    assert_match(/fatal error: shairport-2 can not run on this system/, stderr.string)
  end
end
