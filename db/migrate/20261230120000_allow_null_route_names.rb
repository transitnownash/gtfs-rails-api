# frozen_string_literal: true

# GTFS requires only one of route_short_name / route_long_name.
class AllowNullRouteNames < ActiveRecord::Migration[8.1]
  def change
    change_column_null :routes, :route_short_name, true
    change_column_null :routes, :route_long_name, true
  end
end
