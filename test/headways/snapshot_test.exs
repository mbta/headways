defmodule Headways.SnapshotTest do
  use ExUnit.Case, async: true

  alias Headways.{Snapshot, TimeWindow}

  @window %TimeWindow{
    start_time: TimeWindow.local_datetime(~D[2026-09-30], ~T[07:00:00]),
    end_time: TimeWindow.local_datetime(~D[2026-09-30], ~T[09:00:00])
  }

  @snapshot %Snapshot{
    stop_id: "place-jfk",
    direction_id: 0,
    route_ids: ["Red"],
    window: @window,
    result: {:ok, {4, 7}}
  }

  describe "to_map/1" do
    test "serializes route, window, range, and status" do
      assert Snapshot.to_map(@snapshot) == %{
               "stop_id" => "place-jfk",
               "direction_id" => 0,
               "route_ids" => ["Red"],
               "start_time" => "2026-09-30T07:00:00-04:00",
               "end_time" => "2026-09-30T09:00:00-04:00",
               "status" => "ok",
               "range" => [4, 7]
             }
    end

    test "serializes error results with a nil range" do
      for reason <- [:no_service, :insufficient_departures] do
        map = Snapshot.to_map(%{@snapshot | result: {:error, reason}})
        assert map["status"] == Atom.to_string(reason)
        assert map["range"] == nil
      end
    end
  end

  describe "round trips" do
    test "from_map/1 restores every result status" do
      for result <- [{:ok, {4, 7}}, {:error, :no_service}, {:error, :insufficient_departures}] do
        snapshot = %{@snapshot | result: result}
        assert {:ok, ^snapshot} = snapshot |> Snapshot.to_map() |> Snapshot.from_map()
      end
    end

    test "restores child platform snapshots without direction or routes" do
      snapshot = %Snapshot{stop_id: "70085", window: @window, result: {:ok, {8, 13}}}
      assert {:ok, ^snapshot} = snapshot |> Snapshot.encode() |> Snapshot.decode()
    end

    test "encode/1 and decode/1 restore calculated snapshots" do
      schedules =
        for {time, index} <- Enum.with_index([~T[06:50:00], ~T[07:00:00], ~T[07:30:00]]) do
          %Headways.Schedule{
            trip_id: "trip-#{index}",
            stop_id: "70085",
            parent_stop_id: "place-jfk",
            route_id: "Red",
            direction_id: 0,
            departure_time: TimeWindow.local_datetime(~D[2026-11-01], time)
          }
        end

      {:ok, snapshots} = Headways.calculate_day(schedules, ~D[2026-10-31])

      assert {:ok, ^snapshots} = snapshots |> Snapshot.encode() |> Snapshot.decode()
    end

    test "decodes windows into America/New_York" do
      utc_snapshot = %{
        @snapshot
        | window: %TimeWindow{
            start_time: ~U[2026-09-30 11:00:00Z],
            end_time: ~U[2026-09-30 13:00:00Z]
          }
      }

      assert {:ok, %Snapshot{window: window}} =
               utc_snapshot |> Snapshot.encode() |> Snapshot.decode()

      assert window == @window
    end
  end

  describe "decode errors" do
    test "rejects invalid JSON" do
      assert {:error, {:invalid_snapshot, {:invalid_json, _}}} = Snapshot.decode("{")
    end

    test "rejects non-map entries" do
      assert {:error, {:invalid_snapshot, {:not_a_map, 1}}} = Snapshot.decode("[1]")
    end

    test "rejects invalid fields" do
      map = Snapshot.to_map(@snapshot)

      for {key, value, field} <- [
            {"stop_id", nil, "stop_id"},
            {"direction_id", 2, "direction_id"},
            {"route_ids", ["Red", 1], "route_ids"},
            {"start_time", "07:00", "start_time"},
            {"end_time", nil, "end_time"},
            {"status", "unknown", "status"},
            {"range", nil, "range"},
            {"range", [7, 4], "range"},
            {"range", [0, 4], "range"}
          ] do
        assert {:error, {:invalid_snapshot, {:invalid_field, ^field}}} =
                 Snapshot.from_map(Map.put(map, key, value))
      end

      assert {:error, {:invalid_snapshot, {:invalid_field, "range"}}} =
               Snapshot.from_map(%{map | "status" => "no_service"})
    end
  end
end
