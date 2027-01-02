# frozen_string_literal: true

# A small schedule on a north-south line for VehicleEstimates: S1 (36.10) - S2 (36.15) - S3 (36.20)
module EstimatedSchedule
  LON = -86.78
  MONDAY = '2027-01-04'
  SATURDAY = '2027-01-02'

  def build_estimated_schedule
    weekdays = Calendar.create!(service_gid: 'WKDY', monday: true, tuesday: true, wednesday: true, thursday: true,
                                friday: true, saturday: false, sunday: false, start_date: '2026-01-01', end_date: '2027-12-31')
    daily = Calendar.find_by!(service_gid: 'FULLW')
    star = Route.create!(route_gid: 'STAR', route_short_name: '90', route_long_name: 'Star', route_type: '2')
    night = Route.create!(route_gid: 'NIGHT', route_short_name: '99', route_long_name: 'Night Owl', route_type: '3')

    { S1: 36.10, S2: 36.15, S3: 36.20 }.each do |gid, lat|
      Stop.create!(stop_gid: "EST_#{gid}", stop_name: gid.to_s, stop_lat: lat, stop_lon: LON)
    end
    shape('EST_LINE', (0..10).map { |i| 36.10 + (i * 0.01) })
    shape('EST_LOOP', (0..10).map { |i| 36.10 + (i * 0.01) } + (0..9).map { |i| 36.19 - (i * 0.01) })

    trip('STAR1', star, weekdays, 'EST_LINE', [['S1', ' 8:00:00', ' 8:00:00'], ['S2', '08:10:00', '08:12:00'],
                                               ['S3', '08:22:00', '08:22:00']])
    trip('LOOP1', night, daily, 'EST_LOOP', [['S1', '12:00:00', '12:00:00'], ['S3', '12:10:00', '12:10:00'],
                                             ['S2', '12:20:00', '12:20:00'], ['S1', '12:30:00', '12:30:00']])
    trip('NIGHT1', night, daily, nil, [['S1', '24:30:00', '24:30:00'], ['S3', '25:30:00', '25:30:00']])
  end

  private

  def shape(gid, lats)
    points = lats.each_with_index.map { |lat, i| { lat: lat.round(4).to_s, lon: LON.to_s, sequence: (i + 1).to_s } }
    Shape.create!(shape_gid: gid, shape_points: points.to_json)
  end

  def trip(gid, route, calendar, shape_gid, stops)
    trip = Trip.create!(trip_gid: gid, route:, route_gid: route.route_gid, calendar:, service_gid: calendar.service_gid,
                        direction_id: '0', shape_gid:, start_time: stops.first[2], end_time: stops.last[1])
    stops.each_with_index do |(stop, arrival, departure), i|
      StopTime.create!(trip:, trip_gid: gid, stop_gid: "EST_#{stop}", arrival_time: arrival, departure_time: departure,
                       stop_sequence: i + 1)
    end
  end
end
