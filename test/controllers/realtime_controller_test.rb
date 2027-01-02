# frozen_string_literal: true

require 'test_helper'
require 'webmock/minitest'
require_relative '../support/estimated_schedule'

class RealtimeControllerTest < ActionDispatch::IntegrationTest
  include EstimatedSchedule

  setup do
    # Stub real Nashville endpoints for alerts, vehicle_positions, and trip_updates
    stub_request(:any, %r{transitdata.nashvillemta.org/TMGTFSRealTimeWebService/alert/alerts\.pb})
      .to_return(body: File.new('./test/fixtures/files/alerts.pb'), status: 200)
    stub_request(:any, %r{transitdata.nashvillemta.org/TMGTFSRealTimeWebService/vehicle/vehiclepositions\.pb})
      .to_return(body: File.new('./test/fixtures/files/vehicle_positions.pb'), status: 200)
    stub_request(:any, %r{transitdata.nashvillemta.org/TMGTFSRealTimeWebService/tripupdate/tripupdates\.pb})
      .to_return(body: File.new('./test/fixtures/files/trip_updates.pb'), status: 200)
    # Stub example.com endpoints for alerts, vehicle_positions, and trip_updates
    stub_request(:any, %r{example.com/realtime/alerts\.pb})
      .to_return(body: File.new('./test/fixtures/files/alerts.pb'), status: 200)
    stub_request(:any, %r{example.com/realtime/vehicle_positions\.pb})
      .to_return(body: File.new('./test/fixtures/files/vehicle_positions.pb'), status: 200)
    stub_request(:any, %r{example.com/realtime/trip_updates\.pb})
      .to_return(body: File.new('./test/fixtures/files/trip_updates.pb'), status: 200)
  end

  test 'should get alerts' do
    get realtime_alerts_url
    assert_response :success
    json_response = response.parsed_body
    assert_equal 12, json_response.length
    assert_equal JSON.parse(File.new('./test/fixtures/files/alerts.json').read), json_response[0]
  end

  test 'should get vehicle_positions' do
    get realtime_vehicle_positions_url
    assert_response :success
    json_response = response.parsed_body
    assert_equal 66, json_response.length
    assert_equal JSON.parse(File.new('./test/fixtures/files/vehicle_positions.json').read), json_response[0]
  end

  test 'vehicle_positions falls back to schedule estimates when the feed is down' do
    build_estimated_schedule
    stub_request(:any, %r{example.com/realtime/vehicle_positions\.pb}).to_return(status: 500)

    travel_to(Time.zone.parse("#{MONDAY} 08:05:00")) { get realtime_vehicle_positions_url }

    assert_response :success
    assert_equal ['estimated-STAR1'], response.parsed_body.pluck('id')
    assert(response.parsed_body.all? { |entity| entity['estimated'] })
  end

  test 'vehicle_positions estimates when the feed is not configured' do
    build_estimated_schedule
    url = ENV.delete('GTFS_REALTIME_VEHICLE_POSITIONS_URL')

    travel_to(Time.zone.parse("#{MONDAY} 12:15:00")) { get realtime_vehicle_positions_url }

    assert_response :success
    assert_equal ['estimated-LOOP1'], response.parsed_body.pluck('id')
  ensure
    ENV['GTFS_REALTIME_VEHICLE_POSITIONS_URL'] = url
  end

  test 'vehicle_positions appends estimates for scheduled routes only' do
    build_estimated_schedule
    ENV['GTFS_REALTIME_SCHEDULED_ROUTES'] = 'STAR'
    Trip.find_by!(trip_gid: 'LOOP1').update!(start_time: '08:00:00', end_time: '08:30:00')

    travel_to(Time.zone.parse("#{MONDAY} 08:05:00")) { get realtime_vehicle_positions_url }

    assert_response :success
    json_response = response.parsed_body
    assert_equal 67, json_response.length
    assert_equal JSON.parse(File.new('./test/fixtures/files/vehicle_positions.json').read), json_response[0]
    assert(json_response.first(66).none? { |entity| entity.key?('estimated') })
    assert_equal 'estimated-STAR1', json_response.last['id']
  ensure
    ENV.delete('GTFS_REALTIME_SCHEDULED_ROUTES')
  end

  test 'vehicle_positions has no train estimates on a Saturday' do
    build_estimated_schedule
    ENV['GTFS_REALTIME_SCHEDULED_ROUTES'] = 'STAR'

    travel_to(Time.zone.parse("#{SATURDAY} 08:05:00")) { get realtime_vehicle_positions_url }

    assert_response :success
    assert_equal 66, response.parsed_body.length
  ensure
    ENV.delete('GTFS_REALTIME_SCHEDULED_ROUTES')
  end

  test 'should get trip_updates' do
    get realtime_trip_updates_url
    assert_response :success
    json_response = response.parsed_body
    assert_equal 105, json_response.length
    assert_equal JSON.parse(File.new('./test/fixtures/files/trip_updates.json').read), json_response[0]
  end
end
