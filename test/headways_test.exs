defmodule HeadwaysTest do
  use ExUnit.Case, async: true

  alias Headways.{Schedule, Snapshot, TimeWindow}

  @window %TimeWindow{
    start_time: ~U[2026-09-30 11:00:00Z],
    end_time: ~U[2026-09-30 13:00:00Z]
  }

  @schedule %Schedule{
    trip_id: "trip-1",
    stop_id: "70085",
    parent_stop_id: "place-jfk",
    route_id: "Red",
    direction_id: 0,
    departure_time: ~U[2026-09-30 12:04:00Z]
  }

  describe "calculate_day/2" do
    test "returns a stub snapshot for each effective window" do
      assert {:ok, snapshots} = Headways.calculate_day([@schedule], ~D[2026-09-30])

      assert length(snapshots) == 10

      for snapshot <- snapshots do
        assert %Snapshot{
                 stop_id: "70085",
                 direction_id: 0,
                 route_ids: ["Red"],
                 result: {:ok, {7, 12}}
               } = snapshot
      end

      windows = Enum.map(snapshots, & &1.window)

      assert %TimeWindow{
               start_time: ~U[2026-09-30 07:00:00Z],
               end_time: ~U[2026-09-30 11:00:00Z]
             } = utc(hd(windows))

      assert %TimeWindow{
               start_time: ~U[2026-10-01 03:00:00Z],
               end_time: ~U[2026-10-01 07:00:00Z]
             } = utc(List.last(windows))

      for [previous, next] <- Enum.chunk_every(windows, 2, 1, :discard) do
        assert DateTime.compare(previous.end_time, next.start_time) == :eq
      end
    end

    test "returns windows in America/New_York" do
      assert {:ok, [%Snapshot{window: window} | _]} =
               Headways.calculate_day([@schedule], ~D[2026-09-30])

      assert window.start_time.time_zone == "America/New_York"
      assert DateTime.to_time(window.start_time) == ~T[03:00:00]
      assert DateTime.to_time(window.end_time) == ~T[07:00:00]
    end

    test "returns :no_service snapshots for an empty schedule list" do
      assert {:ok, snapshots} = Headways.calculate_day([], ~D[2026-09-30])
      assert length(snapshots) == 10
      assert Enum.all?(snapshots, &(&1.result == {:error, :no_service}))
    end
  end

  describe "effective_windows/1" do
    test "returns contiguous America/New_York windows for the service day" do
      windows = Headways.effective_windows(~D[2026-09-30])

      assert Enum.map(windows, &DateTime.to_time(&1.start_time)) ==
               [~T[03:00:00], ~T[07:00:00], ~T[09:00:00], ~T[11:00:00], ~T[13:00:00]] ++
                 [~T[15:00:00], ~T[17:00:00], ~T[19:00:00], ~T[21:00:00], ~T[23:00:00]]

      assert Enum.all?(windows, &(&1.start_time.time_zone == "America/New_York"))
      assert List.last(windows).end_time.day == 1

      for [previous, next] <- Enum.chunk_every(windows, 2, 1, :discard) do
        assert DateTime.compare(previous.end_time, next.start_time) == :eq
      end
    end

    test "matches the windows used by calculate_day/2" do
      {:ok, snapshots} = Headways.calculate_day([], ~D[2026-09-30])

      assert Enum.map(snapshots, & &1.window) == Headways.effective_windows(~D[2026-09-30])
    end
  end

  describe "calculate_window/2" do
    test "returns a stub snapshot built from the input" do
      assert {:ok,
              %Snapshot{
                stop_id: "70085",
                direction_id: 0,
                route_ids: ["Red"],
                window: @window,
                result: {:ok, {7, 12}}
              }} = Headways.calculate_window([@schedule], @window)
    end

    test "uses parent_stop_id when stop_id is not set" do
      schedule = %{@schedule | stop_id: nil}

      assert {:ok, %Snapshot{stop_id: "place-jfk"}} =
               Headways.calculate_window([schedule], @window)
    end

    test "returns an error for a schedule without a stop_id or parent_stop_id" do
      schedule = %{@schedule | stop_id: nil, parent_stop_id: nil}

      assert {:error, {:invalid_schedule, 0, :missing_stop}} =
               Headways.calculate_window([schedule], @window)

      assert {:error, {:invalid_schedule, 0, :missing_stop}} =
               Headways.calculate_day([schedule], ~D[2026-09-30])
    end

    test "returns a :no_service snapshot for an empty schedule list" do
      assert {:ok, %Snapshot{stop_id: nil, window: @window, result: {:error, :no_service}}} =
               Headways.calculate_window([], @window)
    end
  end

  defp utc(%TimeWindow{start_time: start_time, end_time: end_time}) do
    %TimeWindow{
      start_time: DateTime.shift_zone!(start_time, "Etc/UTC"),
      end_time: DateTime.shift_zone!(end_time, "Etc/UTC")
    }
  end
end
