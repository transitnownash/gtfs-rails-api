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
    get realtime_performance_url(format: :json)
    assert_response :success
    body = response.parsed_body
    trips = body['routes'].flat_map { |route| route['trips'] }.index_by { |trip| trip['trip_gid'] }

    assert_equal Time.zone.now.to_i, body['generated_at']
    assert_equal %w[AAMV AB BFC], body['routes'].pluck('route_gid')

    assert_equal({ 'trip_gid' => 'BFC1', 'trip_headsign' => 'to Furnace Creek Resort', 'delay_seconds' => 600,
                   'status' => 'late', 'stop_sequence' => 2 }, trips['BFC1'])
    assert_equal [-180, 'early'], trips['AAMV3'].values_at('delay_seconds', 'status')
    assert_equal [120, 'on_time', 1], trips['AAMV4'].values_at('delay_seconds', 'status', 'stop_sequence')
    assert_equal [60, 'on_time'], trips['AAMV2'].values_at('delay_seconds', 'status')
    assert_equal [0, 'on_time', 100], trips['BFC2'].values_at('delay_seconds', 'status', 'stop_sequence')
    assert_equal [nil, 'canceled'], trips['AB1'].values_at('delay_seconds', 'status')
    assert_nil trips['UNKNOWN']

    assert_equal [0, nil, 300], body['routes'].pluck('avg_delay_seconds')
    assert_equal({ 'trips_tracked' => 6, 'trips_canceled' => 1, 'avg_trip_delay_seconds' => 120,
                   'avg_route_delay_seconds' => 150, 'on_time_pct' => 0.6, 'early_pct' => 0.2, 'late_pct' => 0.2 },
                 body['summary'])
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

  def feed
    TransitRealtime::FeedMessage.encode(
      TransitRealtime::FeedMessage.new(
        header: { gtfs_realtime_version: '2.0', timestamp: Time.zone.now.to_i },
        entity: [
          trip_update('BFC1', [[2, '09:30']]),
          trip_update('AAMV3', [[1, '12:57']]),
          trip_update('AAMV4', [[1, '15:02'], [2, '16:10']]),
          trip_update('AAMV2', [[2, '11:01']]),
          trip_update('BFC2', [[100, '01:30'], [101, nil]], start_date: '20261029'),
          trip_update('AB1', [], schedule_relationship: :CANCELED),
          trip_update('UNKNOWN', [[1, '12:00']])
        ]
      )
    )
  end

  def trip_update(trip_id, stops, start_date: '20261030', schedule_relationship: :SCHEDULED)
    {
      id: trip_id,
      trip_update: {
        trip: { trip_id:, start_date:, schedule_relationship: },
        stop_time_update: stops.map do |sequence, time|
          next { stop_sequence: sequence, schedule_relationship: :SKIPPED } unless time

          { stop_sequence: sequence, departure: { time: Time.zone.parse("2026-10-30 #{time}").to_i } }
        end
      }
    }
  end
end
