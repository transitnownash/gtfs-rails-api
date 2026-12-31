# frozen_string_literal: true

require 'test_helper'
require 'webmock/minitest'
require Rails.root.join('lib/gtfs_realtime/gtfs-realtime_pb').to_s

class RealtimePerformanceTest < ActionDispatch::IntegrationTest
  FEED_URL = %r{example.com/realtime/trip_updates\.pb}

  setup do
    travel_to Time.zone.parse('2026-10-30 12:00:00')
    stub_request(:any, FEED_URL).to_return(body: feed, status: 200)
  end

  teardown { travel_back }

  test 'computes per-trip delays and summary' do
    stops(:Stop1).update!(stop_code: 'FCR')
    get realtime_performance_url(format: :json)
    assert_response :success
    body = response.parsed_body
    trips = body['routes'].flat_map { |route| route['trips'] }.index_by { |trip| trip['trip_gid'] }

    assert_equal Time.zone.now.to_i, body['generated_at']
    assert_equal %w[AAMV AB BFC], body['routes'].pluck('route_gid')

    assert_equal({ 'trip_gid' => 'BFC1', 'trip_headsign' => 'to Furnace Creek Resort', 'start_time' => '09:20:00',
                   'end_time' => '01:45:00', 'delay_seconds' => 600, 'status' => 'late', 'stop_sequence' => 2,
                   'next_stop_code' => 'FCR', 'next_stop_name' => 'Furnace Creek Resort (Demo)' },
                 trips['BFC1'])
    assert_equal [-180, 'on_time'], trips['AAMV3'].values_at('delay_seconds', 'status')
    assert_equal [60, 'on_time'], trips['AAMV2'].values_at('delay_seconds', 'status')
    assert_equal [7000, 'late'], trips['AAMV1'].values_at('delay_seconds', 'status')
    assert_equal [0, 'on_time', 100], trips['BFC2'].values_at('delay_seconds', 'status', 'stop_sequence')
    assert_equal [nil, 'canceled', '08:00:00', '08:15:00'],
                 trips['AB1'].values_at('delay_seconds', 'status', 'start_time', 'end_time')
    assert_equal [nil, 'canceled', nil, nil, nil, nil, nil],
                 trips['GHOST'].values_at('trip_headsign', 'status', 'start_time', 'end_time', 'delay_seconds',
                                          'next_stop_code', 'next_stop_name')
    assert_nil trips['UNKNOWN']

    assert_equal [60, nil, 300], body['routes'].pluck('median_delay_seconds')
    assert_equal [3, 0, 2], body['routes'].pluck('trips_in_service')
    assert_equal({ 'trips_tracked' => 8, 'trips_canceled' => 2, 'trips_not_departed' => 1,
                   'median_trip_delay_seconds' => 60, 'median_route_delay_seconds' => 180,
                   'on_time_pct' => 0.6, 'early_pct' => 0.0, 'late_pct' => 0.4 },
                 body['summary'])
  end

  test 'marks trips waiting at their first stop as not departed' do
    get realtime_performance_url(format: :json)
    trip = response.parsed_body['routes'].flat_map { |route| route['trips'] }.find { |t| t['trip_gid'] == 'AAMV4' }

    assert_equal [120, 'not_departed', 1], trip.values_at('delay_seconds', 'status', 'stop_sequence')
  end

  test 'counts a trip still at its first stop after its scheduled start' do
    travel_to Time.zone.parse('2026-10-30 12:10:00')
    stub_request(:any, FEED_URL).to_return(body: feed([trip_update('AB2', [[1, '12:15'], [2, '12:25']])]), status: 200)
    get realtime_performance_url(format: :json)
    body = response.parsed_body

    assert_equal [600, 'late', 1], body.dig('routes', 0, 'trips', 0).values_at('delay_seconds', 'status', 'stop_sequence')
    assert_equal [0, 1, 1.0, 600], body['summary'].values_at('trips_not_departed', 'trips_tracked', 'late_pct',
                                                             'median_trip_delay_seconds')
  end

  test 'counts a trip running early before its last stop as early' do
    stub_request(:any, FEED_URL).to_return(body: feed([trip_update('BFC1', [[2, '09:15']])]), status: 200)
    get realtime_performance_url(format: :json)

    assert_equal [-300, 'early'], response.parsed_body.dig('routes', 0, 'trips', 0).values_at('delay_seconds', 'status')
  end

  test 'returns 503 when feed is unavailable' do
    stub_request(:any, FEED_URL).to_return(status: 500)
    get realtime_performance_url(format: :json)
    assert_response :service_unavailable
  end

  test 'returns 503 when feed is not configured' do
    original = ENV.delete('GTFS_REALTIME_TRIP_UPDATES_URL')
    get realtime_performance_url(format: :json)
    assert_response :service_unavailable
    assert_equal 'Missing GTFS_REALTIME_TRIP_UPDATES_URL', response.parsed_body['error']
  ensure
    ENV['GTFS_REALTIME_TRIP_UPDATES_URL'] = original
  end

  private

  def feed(entity = default_entities)
    TransitRealtime::FeedMessage.encode(
      TransitRealtime::FeedMessage.new(header: { gtfs_realtime_version: '2.0', timestamp: Time.zone.now.to_i }, entity:)
    )
  end

  def default_entities
    [
      trip_update('BFC1', [[2, '09:30']]),
      trip_update('AAMV3', [[2, '13:57']]),
      trip_update('AAMV4', [[1, '15:02'], [2, '16:10']]),
      trip_update('AAMV2', [[2, '11:01']]),
      trip_update('AAMV1', [[2, '10:56:40']]),
      trip_update('BFC2', [[100, '01:30'], [101, nil]], start_date: '20261029'),
      trip_update('AB1', [], schedule_relationship: :CANCELED),
      trip_update('GHOST', [], schedule_relationship: :CANCELED, route_id: 'AB'),
      trip_update('UNKNOWN', [[1, '12:00']])
    ]
  end

  def trip_update(trip_id, stops, start_date: '20261030', schedule_relationship: :SCHEDULED, route_id: nil)
    {
      id: trip_id,
      trip_update: {
        trip: { trip_id:, start_date:, schedule_relationship:, route_id: }.compact,
        stop_time_update: stops.map do |sequence, time|
          next { stop_sequence: sequence, schedule_relationship: :SKIPPED } unless time

          { stop_sequence: sequence, departure: { time: Time.zone.parse("2026-10-30 #{time}").to_i } }
        end
      }
    }
  end
end
