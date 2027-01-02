# frozen_string_literal: true

##
# Realtime Controller
class RealtimeController < ApplicationController
  CACHE_TTL = RealtimeFeeds::CACHE_TTL

  def alerts
    render_feed(:alerts)
  end

  # Live positions plus schedule estimates for routes without realtime coverage; all estimates when the feed is down
  def vehicle_positions
    expires_in CACHE_TTL, public: true
    live = live_vehicle_positions
    return render json: with_reasons(VehicleEstimates.call) if live.nil?

    estimates = with_reasons(VehicleEstimates.call(route_gids: scheduled_route_gids))
    render json: estimates.empty? ? live : append_json(live, estimates)
  rescue StandardError => e
    Rails.logger.error("Realtime vehicle_positions error: #{e.class}: #{e.message}")
    render json: { error: 'Realtime data unavailable', data: [] }, status: :service_unavailable
  end

  def trip_updates
    render_feed(:trip_updates)
  end

  def performance
    render_feed(:trip_updates, ttl: RealtimePerformance::CACHE_TTL) { RealtimePerformance.call }
  end

  private

  def live_vehicle_positions
    return unless RealtimeFeeds.configured?(:vehicle_positions)

    RealtimeFeeds.json(:vehicle_positions)
  rescue StandardError => e
    Rails.logger.error("Realtime vehicle_positions error: #{e.class}: #{e.message}")
    nil
  end

  def scheduled_route_gids
    ENV.fetch('GTFS_REALTIME_SCHEDULED_ROUTES', '').split(',').map(&:strip).compact_blank
  end

  # no_realtime routes never have live data; anything else is estimated only because the feed is down
  def with_reasons(estimates)
    scheduled = scheduled_route_gids
    estimates.map do |entity|
      reason = scheduled.include?(entity.dig(:vehicle, :trip, :route_id)) ? 'no_realtime' : 'feed_unavailable'
      { id: entity[:id], estimated: true, estimated_reason: reason, vehicle: entity[:vehicle] }
    end
  end

  # Splices onto the cached live body rather than re-parsing it
  def append_json(live, estimates)
    return estimates.to_json if live.strip == '[]'

    "#{live.strip.delete_suffix(']')},#{estimates.to_json.delete_prefix('[')}"
  end

  def render_feed(feed, ttl: CACHE_TTL)
    env_name = RealtimeFeeds::URL_ENV.fetch(feed)
    return render json: { error: "Missing #{env_name}" }, status: :service_unavailable unless RealtimeFeeds.configured?(feed)

    expires_in ttl, public: true
    render json: block_given? ? yield : RealtimeFeeds.json(feed)
  rescue StandardError => e
    Rails.logger.error("Realtime #{feed} error: #{e.class}: #{e.message}")
    render json: { error: 'Realtime data unavailable', data: [] }, status: :service_unavailable
  end
end
