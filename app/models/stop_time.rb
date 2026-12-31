# frozen_string_literal: true

##
# Stop Time Model
class StopTime < ApplicationRecord
  belongs_to :trip, dependent: :destroy
  has_one :stop, foreign_key: :stop_gid, primary_key: :stop_gid, inverse_of: :stop_times, dependent: :destroy

  default_scope { order(arrival_time: :asc, stop_sequence: :asc) }

  def as_json(_options = {})
    super include: [:stop]
  end

  def self.link_trips_and_stops!
    connection.execute(<<~SQL.squish)
      UPDATE #{quoted_table_name} st JOIN #{Trip.quoted_table_name} t ON t.trip_gid = st.trip_gid
      SET st.trip_id = t.id
    SQL
    connection.execute(<<~SQL.squish)
      UPDATE #{quoted_table_name} st JOIN #{Stop.quoted_table_name} s ON s.stop_gid = st.stop_gid
      SET st.stop_id = s.id
    SQL
  end

  def self.hash_from_gtfs(row)
    record = {}
    record[:trip_gid] = row.trip_id
    record[:arrival_time] = row.arrival_time
    record[:departure_time] = row.departure_time
    record[:stop_gid] = row.stop_id
    record[:stop_sequence] = row.stop_sequence
    record[:stop_headsign] = row.stop_headsign
    record[:pickup_type] = row.pickup_type
    record[:drop_off_type] = row.drop_off_type
    record[:shape_dist_traveled] = row.shape_dist_traveled
    record[:timepoint] = row.timepoint

    record
  end
end
