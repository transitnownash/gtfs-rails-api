# frozen_string_literal: true

# Vehicle positions estimated from the static schedule, shaped like decoded vehicle_positions entities.
module VehicleEstimates
  GEOMETRY_TTL = 1.day

  class << self
    def call(now: Time.zone.now, route_gids: nil)
      return [] if route_gids && route_gids.empty?

      key = "realtime_feeds/vehicle_estimates/#{route_gids&.sort&.join(',') || 'all'}"
      Rails.cache.fetch(key, expires_in: RealtimeFeeds::CACHE_TTL, race_condition_ttl: RealtimeFeeds::RACE_CONDITION_TTL) do
        compute(now, route_gids)
      end
    end

    private

    def compute(now, route_gids)
      trips = active_trips(now, route_gids)
      stop_times = stop_times_by_trip(trips.pluck(:trip_gid))
      geometries = shape_geometries(trips.filter_map { |trip| trip[:shape_gid] }.uniq)

      trips.filter_map do |trip|
        rows = stop_times[trip[:trip_gid]]
        next if rows.blank?

        position = position(rows, (now - trip[:midnight]).to_i, geometries[trip[:shape_gid]])
        entity(trip, position, now) if position
      end
    end

    # Today's trips, plus yesterday's trips still running past 24:00
    def active_trips(now, route_gids)
      today = now.to_date
      [today, today - 1].flat_map do |day|
        midnight = day.in_time_zone
        elapsed = (now - midnight).to_i
        # Feed times may be space-padded (" 5:40:00"), so compare as seconds rather than strings
        scope = Trip.unscope(:order).active(day.iso8601)
                    .where('TIME_TO_SEC(trips.start_time) <= :elapsed AND TIME_TO_SEC(trips.end_time) >= :elapsed', elapsed:)
        scope = scope.where(route_gid: route_gids) if route_gids
        scope.pluck(:trip_gid, :route_gid, :direction_id, :shape_gid).map do |trip_gid, route_gid, direction_id, shape_gid|
          { trip_gid:, route_gid:, direction_id:, shape_gid:, midnight: }
        end
      end
    end

    def stop_times_by_trip(trip_gids)
      StopTime.unscope(:order).joins(:stop).where(trip_gid: trip_gids).order(:trip_gid, :stop_sequence)
              .pluck(:trip_gid, :stop_gid, :arrival_time, :departure_time, 'stops.stop_lat', 'stops.stop_lon')
              .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(trip_gid, stop_gid, arrival, departure, lat, lon), result|
        result[trip_gid] << { stop_gid:, arrival: GtfsTime.seconds(arrival), departure: GtfsTime.seconds(departure),
                              lat: lat.to_f, lon: lon.to_f }
      end
    end

    def shape_geometries(shape_gids)
      keys = Shape.where(shape_gid: shape_gids).pluck(:shape_gid, :updated_at).to_h do |shape_gid, updated_at|
        [shape_gid, "vehicle_estimates/shape/#{shape_gid}/#{updated_at.to_i}"]
      end
      return {} if keys.empty?

      cached = Rails.cache.fetch_multi(*keys.values, expires_in: GEOMETRY_TTL) do |key|
        geometry(Shape.find_by!(shape_gid: keys.key(key)))
      end
      keys.transform_values { |key| cached[key] }.compact
    end

    def geometry(shape)
      points = shape.points.sort_by { |point| point['sequence'].to_i }.map { |point| [point['lat'].to_f, point['lon'].to_f] }
      ShapeGeometry.build(points)&.merge(key: "#{shape.shape_gid}/#{shape.updated_at.to_i}")
    end

    # Trips without a shape travel in straight lines between their stops
    def position(rows, elapsed, geometry)
      index = rows.rindex { |row| row[:arrival] <= elapsed }
      geometry ||= ShapeGeometry.build(rows.map { |row| coords(row) })&.merge(key: 'stops')
      return unless index && geometry

      current = rows[index]
      following = rows[index + 1]
      dists = stop_dists(rows, geometry)
      if elapsed <= current[:departure] || following.nil?
        _, _, bearing = ShapeGeometry.point_at(geometry, dists[index])
        return [current[:lat], current[:lon], bearing]
      end

      dist = dists[index] + (fraction(current, following, elapsed) * (dists[index + 1] - dists[index]))
      ShapeGeometry.point_at(geometry, dist)
    end

    def fraction(current, following, elapsed)
      span = following[:arrival] - current[:departure]
      span.positive? ? (elapsed - current[:departure]).fdiv(span).clamp(0.0, 1.0) : 0.0
    end

    def coords(row)
      [row[:lat], row[:lon]]
    end

    # Distance along the shape for each stop, projected in order so a later stop never lands behind an earlier one
    def stop_dists(rows, geometry)
      digest = Digest::MD5.hexdigest(rows.map { |row| "#{row[:stop_gid]}:#{row[:lat]}:#{row[:lon]}" }.join('|'))
      Rails.cache.fetch("vehicle_estimates/stop_dists/#{geometry[:key]}/#{digest}", expires_in: GEOMETRY_TTL) do
        from = 0
        rows.map do |row|
          from, dist = ShapeGeometry.project(geometry, coords(row), from)
          dist
        end
      end
    end

    def entity(trip, (latitude, longitude, bearing), now)
      {
        id: "estimated-#{trip[:trip_gid]}",
        estimated: true,
        vehicle: {
          trip: { trip_id: trip[:trip_gid], start_date: trip[:midnight].strftime('%Y%m%d'), route_id: trip[:route_gid],
                  direction_id: trip[:direction_id]&.to_i }.compact,
          position: { latitude: latitude.round(6), longitude: longitude.round(6), bearing: },
          timestamp: now.to_i
        }
      }
    end
  end
end
