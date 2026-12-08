defmodule Headways.TimeWindowTest do
  use ExUnit.Case, async: false

  alias Headways.TimeWindow

  defmodule RecordingTimeZoneDatabase do
    @behaviour Calendar.TimeZoneDatabase

    @impl true
    def time_zone_period_from_utc_iso_days(iso_days, time_zone) do
      send(self(), :recording_database_used)
      Tz.TimeZoneDatabase.time_zone_period_from_utc_iso_days(iso_days, time_zone)
    end

    @impl true
    def time_zone_periods_from_wall_datetime(naive_datetime, time_zone) do
      send(self(), :recording_database_used)
      Tz.TimeZoneDatabase.time_zone_periods_from_wall_datetime(naive_datetime, time_zone)
    end
  end

  describe "local_datetime/2" do
    test "resolves a wall-clock time in America/New_York" do
      datetime = TimeWindow.local_datetime(~D[2026-09-30], ~T[07:00:00])

      assert datetime.time_zone == "America/New_York"
      assert DateTime.compare(datetime, ~U[2026-09-30 11:00:00Z]) == :eq
    end

    test "resolves an ambiguous time to the earlier instant" do
      datetime = TimeWindow.local_datetime(~D[2026-11-01], ~T[01:30:00])

      assert DateTime.compare(datetime, ~U[2026-11-01 05:30:00Z]) == :eq
    end

    test "resolves a skipped time to the first instant after the gap" do
      datetime = TimeWindow.local_datetime(~D[2026-03-08], ~T[02:30:00])

      assert DateTime.compare(datetime, ~U[2026-03-08 07:00:00Z]) == :eq
    end

    test "falls back to Tz when only the UTC database is configured" do
      assert Calendar.get_time_zone_database() == Calendar.UTCOnlyTimeZoneDatabase

      assert %DateTime{time_zone: "America/New_York"} =
               TimeWindow.local_datetime(~D[2026-09-30], ~T[07:00:00])
    end

    test "uses the application's configured time zone database" do
      Calendar.put_time_zone_database(RecordingTimeZoneDatabase)
      on_exit(fn -> Calendar.put_time_zone_database(Calendar.UTCOnlyTimeZoneDatabase) end)

      TimeWindow.local_datetime(~D[2026-09-30], ~T[07:00:00])

      assert_received :recording_database_used
    end
  end
end
