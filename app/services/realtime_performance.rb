# frozen_string_literal: true

# Moment-in-time on-time performance computed from the trip updates feed and static stop times.
module RealtimePerformance
  CACHE_KEY = 'realtime_feeds/performance'
  CACHE_TTL = 30.seconds
  EARLY_THRESHOLD = -60
  LATE_THRESHOLD = 300
  CANCELED = [3, 7].freeze
  SKIPPED = 1
  IN_SERVICE = %w[early on_time late].freeze
  UNMEASURED = { delay_seconds: nil, stop_sequence: nil, next_stop_code: nil, next_stop_name: nil }.freeze

  class << self
    def call(now: Time.zone.now)
      Rails.cache.fetch(CACHE_KEY, expires_in: CACHE_TTL, race_condition_ttl: RealtimeFeeds::RACE_CONDITION_TTL) do
        compute(RealtimeFeeds.entities(:trip_updates), now)
      end
    end

    private

    def compute(entities, now)
      updates = entities.filter_map { |entity| entity[:trip_update] }
      static = static_stop_times(updates.filter_map { |update| update.dig(:trip, :trip_id) })

      trips = updates.filter_map { |update| evaluate(update, static, now) }
      routes = trips.group_by { |trip| trip.delete(:route_gid) }.sort_by { |route_gid, _| route_gid.to_s }.map do |route_gid, route_trips|
        in_service = route_trips.select { |trip| IN_SERVICE.include?(trip[:status]) }
        { route_gid:, median_delay_seconds: median(in_service.pluck(:delay_seconds)), trips_in_service: in_service.size,
          trips: route_trips }
      end

      { generated_at: now.to_i, summary: summary(trips, routes), routes: }
    end

    def static_stop_times(trip_gids)
      rows = StopTime.unscope(:order).joins(:trip).left_joins(:stop).where(trip_gid: trip_gids)
                     .pluck(:trip_gid, :stop_sequence, :arrival_time, :departure_time, 'trips.route_gid',
                            'trips.trip_headsign', 'stops.stop_code', 'stops.stop_name')
      static = rows.each_with_object({}) do |(trip_gid, sequence, arrival, departure, route_gid, headsign, code, name), result|
        trip = result[trip_gid] ||= { route_gid:, trip_headsign: headsign, stop_times: {}, stops: {} }
        trip[:stop_times][sequence] = departure.presence || arrival
        trip[:stops][sequence] = { next_stop_code: code, next_stop_name: name }
      end
      static.each_value { |trip| trip[:start_time], trip[:end_time] = trip[:stop_times].minmax_by(&:first).map(&:last) }
    end

    def evaluate(update, static, now)
      descriptor = update[:trip]
      trip = static[descriptor[:trip_id]]
      base = { route_gid: trip&.dig(:route_gid) || descriptor[:route_id], trip_gid: descriptor[:trip_id],
               trip_headsign: nil, start_time: nil, end_time: nil }.merge(trip.to_h.slice(:trip_headsign, :start_time, :end_time))
      return base.merge(UNMEASURED, status: 'canceled') if CANCELED.include?(descriptor[:schedule_relationship])
      return unless trip

      stop_update = current_stop_update(update, trip[:stop_times], now)
      return base.merge(UNMEASURED, status: 'no_data') unless stop_update

      scheduled = service_day(descriptor[:start_date], now) + gtfs_seconds(trip[:stop_times][stop_update[:stop_sequence]])
      delay = predicted_time(stop_update) - scheduled.to_i
      base.merge(delay_seconds: delay, status: status(delay, stop_update, trip[:stop_times], scheduled, now),
                 stop_sequence: stop_update[:stop_sequence], **trip[:stops][stop_update[:stop_sequence]])
    end

    def current_stop_update(update, stop_times, now)
      candidates = Array(update[:stop_time_update]).select do |stop_update|
        stop_update[:schedule_relationship] != SKIPPED && predicted_time(stop_update) && stop_times.key?(stop_update[:stop_sequence])
      end
      candidates.find { |stop_update| predicted_time(stop_update) >= now.to_i } || candidates.last
    end

    def predicted_time(stop_update)
      stop_update.dig(:departure, :time) || stop_update.dig(:arrival, :time)
    end

    def service_day(start_date, now)
      date = start_date.present? ? Date.strptime(start_date, '%Y%m%d') : now.to_date
      Time.zone.local(date.year, date.month, date.day)
    end

    def gtfs_seconds(value)
      hours, minutes, seconds = value.split(':').map(&:to_i)
      (hours * 3600) + (minutes * 60) + seconds
    end

    def status(delay, stop_update, stop_times, scheduled, now)
      first_stop = stop_update[:stop_sequence] == stop_times.keys.min
      return 'not_departed' if first_stop && [predicted_time(stop_update), scheduled.to_i].min >= now.to_i
      # Running early into the last stop doesn't strand riders; the bus waits there for its next trip
      return 'early' if delay < EARLY_THRESHOLD && stop_update[:stop_sequence] != stop_times.keys.max
      return 'late' if delay > LATE_THRESHOLD

      'on_time'
    end

    def summary(trips, routes)
      in_service = trips.select { |trip| IN_SERVICE.include?(trip[:status]) }
      {
        trips_tracked: trips.size,
        trips_canceled: trips.count { |trip| trip[:status] == 'canceled' },
        trips_not_departed: trips.count { |trip| trip[:status] == 'not_departed' },
        median_trip_delay_seconds: median(in_service.pluck(:delay_seconds)),
        median_route_delay_seconds: median(routes.filter_map { |route| route[:median_delay_seconds] }),
        on_time_pct: share(in_service, 'on_time'),
        early_pct: share(in_service, 'early'),
        late_pct: share(in_service, 'late')
      }
    end

    def median(values)
      return if values.empty?

      sorted = values.sort
      mid = sorted.size / 2
      (sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0).round
    end

    def share(trips, status)
      return 0 if trips.empty?

      (trips.count { |trip| trip[:status] == status }.to_f / trips.size).round(2)
    end
  end
end
