# frozen_string_literal: true

# Moment-in-time on-time performance computed from the trip updates feed and static stop times.
module RealtimePerformance
  CACHE_KEY = 'realtime_feeds/performance'
  CACHE_TTL = 30.seconds
  EARLY_THRESHOLD = -60
  LATE_THRESHOLD = 300
  CANCELED = [3, 7].freeze
  SKIPPED = 1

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
      routes = trips.group_by { |trip| trip.delete(:route_gid) }.sort_by(&:first).map do |route_gid, route_trips|
        { route_gid:, avg_delay_seconds: average(route_trips.filter_map { |trip| trip[:delay_seconds] }), trips: route_trips }
      end

      { generated_at: now.to_i, summary: summary(trips, routes), routes: }
    end

    def static_stop_times(trip_gids)
      StopTime.unscope(:order).joins(:trip).where(trip_gid: trip_gids)
              .pluck(:trip_gid, :stop_sequence, :arrival_time, :departure_time, 'trips.route_gid', 'trips.trip_headsign')
              .each_with_object({}) do |(trip_gid, sequence, arrival, departure, route_gid, headsign), result|
        trip = result[trip_gid] ||= { route_gid:, trip_headsign: headsign, stop_times: {} }
        trip[:stop_times][sequence] = departure.presence || arrival
      end
    end

    def evaluate(update, static, now)
      descriptor = update[:trip]
      trip = static[descriptor[:trip_id]]
      base = {
        route_gid: trip&.dig(:route_gid) || descriptor[:route_id],
        trip_gid: descriptor[:trip_id],
        trip_headsign: trip&.dig(:trip_headsign)
      }
      return base.merge(delay_seconds: nil, status: 'canceled', stop_sequence: nil) if CANCELED.include?(descriptor[:schedule_relationship])
      return unless trip

      stop_update = current_stop_update(update, trip[:stop_times], now)
      return base.merge(delay_seconds: nil, status: 'no_data', stop_sequence: nil) unless stop_update

      scheduled = service_day(descriptor[:start_date], now) + gtfs_seconds(trip[:stop_times][stop_update[:stop_sequence]])
      delay = predicted_time(stop_update) - scheduled.to_i
      base.merge(delay_seconds: delay, status: status(delay), stop_sequence: stop_update[:stop_sequence])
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

    def status(delay)
      return 'early' if delay < EARLY_THRESHOLD
      return 'late' if delay > LATE_THRESHOLD

      'on_time'
    end

    def summary(trips, routes)
      delays = trips.filter_map { |trip| trip[:delay_seconds] }
      {
        trips_tracked: trips.size,
        trips_canceled: trips.count { |trip| trip[:status] == 'canceled' },
        avg_trip_delay_seconds: average(delays),
        avg_route_delay_seconds: average(routes.filter_map { |route| route[:avg_delay_seconds] }),
        on_time_pct: share(trips, 'on_time', delays.size),
        early_pct: share(trips, 'early', delays.size),
        late_pct: share(trips, 'late', delays.size)
      }
    end

    def average(values)
      return if values.empty?

      (values.sum.to_f / values.size).round
    end

    def share(trips, status, total)
      return 0 if total.zero?

      (trips.count { |trip| trip[:status] == status }.to_f / total).round(2)
    end
  end
end
