module Shairport2
  module Timing
    ClockSample = Data.define(:master_clock_id, :local_time, :local_to_master_time_offset,
                              :master_clock_start_time)
    ClockReading = Data.define(:status, :sample)
  end
end
