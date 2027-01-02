# frozen_string_literal: true

require 'test_helper'
require_relative '../support/estimated_schedule'

class VehicleEstimatesTest < ActiveSupport::TestCase
  include EstimatedSchedule

  setup { build_estimated_schedule }

  def estimates_at(time, route_gids: nil)
    VehicleEstimates.call(now: Time.zone.parse(time), route_gids:).index_by { |entity| entity[:vehicle][:trip][:trip_id] }
  end

  test 'interpolates between the two stops along the shape by scheduled time' do
    entity = estimates_at("#{MONDAY} 08:05:00")['STAR1']

    assert entity[:estimated]
    assert_equal 'estimated-STAR1', entity[:id]
    assert_equal({ trip_id: 'STAR1', start_date: '20270104', route_id: 'STAR', direction_id: 0 }, entity[:vehicle][:trip])
    assert_in_delta 36.125, entity[:vehicle][:position][:latitude], 0.0005
    assert_in_delta LON, entity[:vehicle][:position][:longitude], 0.0001
    assert_equal 0, entity[:vehicle][:position][:bearing]
    assert_equal Time.zone.parse("#{MONDAY} 08:05:00").to_i, entity[:vehicle][:timestamp]
    assert_not entity[:vehicle].key?(:vehicle)
  end

  test 'stays at the stop while dwelling' do
    position = estimates_at("#{MONDAY} 08:11:00")['STAR1'][:vehicle][:position]

    assert_equal({ latitude: 36.15, longitude: LON, bearing: 0 }, position)
  end

  test 'projects stops forward along a shape that doubles back' do
    position = estimates_at("#{MONDAY} 12:15:00")['LOOP1'][:vehicle][:position]

    assert_in_delta 36.175, position[:latitude], 0.0005
    assert_equal 180, position[:bearing]
  end

  test 'finds trips past midnight on the previous service day, without a shape' do
    entity = estimates_at('2027-01-05 00:45:00')['NIGHT1']

    assert_equal '20270104', entity[:vehicle][:trip][:start_date]
    assert_in_delta 36.125, entity[:vehicle][:position][:latitude], 0.0005
    assert_equal 0, entity[:vehicle][:position][:bearing]
  end

  test 'weekday-only service has no trips on a Saturday' do
    assert_not estimates_at("#{SATURDAY} 08:05:00").key?('STAR1')
  end

  test 'limits to the given routes' do
    assert_equal ['STAR1'], estimates_at("#{MONDAY} 08:05:00", route_gids: ['STAR']).keys
    assert_empty VehicleEstimates.call(now: Time.zone.parse("#{MONDAY} 08:05:00"), route_gids: [])
  end

  test 'skips trips that are not running now' do
    assert_empty estimates_at("#{MONDAY} 09:00:00")
  end
end
