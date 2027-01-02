# frozen_string_literal: true

# GTFS "HH:MM:SS" times, which count from the service day's midnight and can pass 24:00:00.
module GtfsTime
  module_function

  def seconds(value)
    hours, minutes, seconds = value.split(':').map(&:to_i)
    (hours * 3600) + (minutes * 60) + seconds
  end
end
