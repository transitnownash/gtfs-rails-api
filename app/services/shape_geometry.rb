# frozen_string_literal: true

# Distance and bearing math along a shape, given as [[lat, lon], ...] with cumulative distances in meters.
module ShapeGeometry
  EARTH_RADIUS = 6_371_000.0
  # A point locks onto the first pass of the shape within SNAP_RADIUS once the scan is LOOKAHEAD meters beyond it
  SNAP_RADIUS = 100.0
  LOOKAHEAD = 1_000.0

  module_function

  def build(points)
    return if points.size < 2

    dists = points.each_cons(2).reduce([0.0]) { |acc, (origin, target)| acc << (acc.last + distance(origin, target)) }
    { points:, dists: }
  end

  # Segment index and distance along the shape nearest to point, searching forward from segment `from`
  def project(geometry, point, from)
    points = geometry[:points]
    dists = geometry[:dists]
    best = nil
    (from...(points.size - 1)).each do |segment|
      offset, fraction = nearest_on_segment(point, points[segment], points[segment + 1])
      best = [offset, segment, fraction] if best.nil? || offset < best[0]
      break if best[0] <= SNAP_RADIUS && dists[segment] - dists[best[1]] > LOOKAHEAD
    end
    _, segment, fraction = best
    [segment, dists[segment] + (fraction * (dists[segment + 1] - dists[segment]))]
  end

  # [lat, lon, bearing] at a distance along the shape
  def point_at(geometry, dist)
    points = geometry[:points]
    dists = geometry[:dists]
    segment = ((dists.bsearch_index { |value| value > dist } || dists.size) - 1).clamp(0, points.size - 2)
    origin = points[segment]
    target = points[segment + 1]
    length = dists[segment + 1] - dists[segment]
    fraction = length.positive? ? ((dist - dists[segment]) / length).clamp(0.0, 1.0) : 0.0
    [origin[0] + (fraction * (target[0] - origin[0])), origin[1] + (fraction * (target[1] - origin[1])), bearing(origin, target)]
  end

  # Meters from point to the segment origin-target, and the fraction along it of the closest point
  def nearest_on_segment(point, origin, target)
    scale = Math.cos(radians(point[0]))
    ox = (origin[1] - point[1]) * scale
    oy = origin[0] - point[0]
    dx = (target[1] - origin[1]) * scale
    dy = target[0] - origin[0]
    length = (dx * dx) + (dy * dy)
    fraction = length.zero? ? 0.0 : (-((ox * dx) + (oy * dy)) / length).clamp(0.0, 1.0)
    [Math.hypot(ox + (fraction * dx), oy + (fraction * dy)) * radians(1) * EARTH_RADIUS, fraction]
  end

  def distance(origin, target)
    dlat = radians(target[0] - origin[0])
    dlon = radians(target[1] - origin[1])
    h = (Math.sin(dlat / 2)**2) + (Math.cos(radians(origin[0])) * Math.cos(radians(target[0])) * (Math.sin(dlon / 2)**2))
    2 * EARTH_RADIUS * Math.asin(Math.sqrt(h))
  end

  # Whole degrees clockwise from north
  def bearing(origin, target)
    lat1 = radians(origin[0])
    lat2 = radians(target[0])
    dlon = radians(target[1] - origin[1])
    y = Math.sin(dlon) * Math.cos(lat2)
    x = (Math.cos(lat1) * Math.sin(lat2)) - (Math.sin(lat1) * Math.cos(lat2) * Math.cos(dlon))
    (Math.atan2(y, x) * 180 / Math::PI).round % 360
  end

  def radians(degrees)
    degrees * Math::PI / 180
  end
end
