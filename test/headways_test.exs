defmodule HeadwaysTest do
  use ExUnit.Case, async: true

  alias Headways.{Schedule, ScheduleGroup, Snapshot, TimeWindow}

  @service_day ~D[2026-09-30]

  describe "calculate_window/2 with a Schedule list" do
    test "calculates JFK/UMass platform and combined station headways" do
      schedules =
        departures("70085", "place-jfk", "Red", ["07:00", "07:08", "07:21", "07:30"]) ++
          departures("70095", "place-jfk", "Red", ["07:04", "07:16", "07:26"])

      assert {:ok, snapshots} = Headways.calculate_window(schedules, window("07:00", "09:00"))

      assert [
               %Snapshot{stop_id: "70085", route_ids: ["Red"], result: {:ok, {8, 13}}},
               %Snapshot{stop_id: "70095", route_ids: ["Red"], result: {:ok, {10, 12}}},
               %Snapshot{stop_id: "place-jfk", route_ids: ["Red"], result: {:ok, {4, 8}}}
             ] = snapshots

      assert Enum.all?(snapshots, &(&1.direction_id == 0))
      assert Enum.all?(snapshots, &(&1.window == window("07:00", "09:00")))
    end

    test "calculates combined and per-branch Green Line headways at a shared station when platform IDs included" do
      schedules =
        departures("70154", "place-coecl", "Green-B", ["07:00", "07:05", "07:12"]) ++
          departures("70154", "place-coecl", "Green-D", ["07:03", "07:10", "07:18"])

      assert {:ok,
              [
                %Snapshot{
                  stop_id: "70154",
                  route_ids: ["Green-B"],
                  result: {:ok, {5, 7}}
                },
                %Snapshot{
                  stop_id: "70154",
                  route_ids: ["Green-D"],
                  result: {:ok, {7, 8}}
                },
                %Snapshot{
                  stop_id: "place-coecl",
                  route_ids: ["Green-B", "Green-D"],
                  result: {:ok, {2, 6}}
                }
              ]} = Headways.calculate_window(schedules, window("07:00", "09:00"))
    end

    test "calculates combined Green Line headways at a shared station when no platform IDs included" do
      schedules =
        departures(nil, "place-coecl", "Green-B", ["07:00", "07:05", "07:12"]) ++
          departures(nil, "place-coecl", "Green-D", ["07:03", "07:10", "07:18"])

      assert {:ok,
              [
                %Snapshot{
                  stop_id: "place-coecl",
                  route_ids: ["Green-B", "Green-D"],
                  result: {:ok, {2, 6}}
                }
              ]} = Headways.calculate_window(schedules, window("07:00", "09:00"))
    end

    test "treats windows as half-open, so a boundary departure belongs to the later window" do
      schedules = departures("70085", nil, "Red", ["08:50", "09:00", "09:10", "09:15"])

      assert {:ok, [%Snapshot{result: {:error, :insufficient_departures}}]} =
               Headways.calculate_window(schedules, window("07:00", "09:00"))

      assert {:ok, [%Snapshot{result: {:ok, {5, 10}}}]} =
               Headways.calculate_window(schedules, window("09:00", "11:00"))
    end

    test "returns :no_service when the stop has no departures in the window" do
      schedules = departures("70085", nil, "Red", ["12:00", "12:10"])

      assert {:ok, [%Snapshot{stop_id: "70085", result: {:error, :no_service}}]} =
               Headways.calculate_window(schedules, window("07:00", "09:00"))
    end

    test "ignores duplicate departure records" do
      schedules = departures("70085", nil, "Red", ["07:00", "07:10", "07:20", "07:25"])
      schedules = [Enum.at(schedules, 1) | schedules]

      assert {:ok, [%Snapshot{result: {:ok, {5, 10}}}]} =
               Headways.calculate_window(schedules, window("07:00", "09:00"))
    end

    test "rounds intervals to the nearest minute with a minimum floor" do
      schedules =
        departures("70085", nil, "Red", ["07:00:00", "07:07:29", "07:14:59"]) ++
          departures("70085", nil, "Red", ["07:14:59"], "other")

      assert {:ok, [%Snapshot{result: {:ok, {2, 8}}}]} =
               Headways.calculate_window(schedules, window("07:00", "09:00"))
    end

    test "does not return ranges with equal min and max" do
      schedules = departures("70085", nil, "Red", ["07:00", "07:10", "07:20"])

      assert {:ok, [%Snapshot{result: {:ok, {10, 11}}}]} =
               Headways.calculate_window(schedules, window("07:00", "09:00"))
    end

    test "accepts a window given in UTC and returns the America/New_York window" do
      utc_window = %TimeWindow{
        start_time: ~U[2026-09-30 11:00:00Z],
        end_time: ~U[2026-09-30 13:00:00Z]
      }

      schedules = departures("70085", nil, "Red", ["07:00", "07:05", "07:08"])

      assert {:ok, [%Snapshot{window: returned, result: {:ok, {3, 5}}}]} =
               Headways.calculate_window(schedules, utc_window)

      assert returned == window("07:00", "09:00")
    end

    test "returns no snapshots for an empty schedule list" do
      assert {:ok, []} = Headways.calculate_window([], window("07:00", "09:00"))
    end

    test "returns validation errors before calculating" do
      [schedule | _] = departures("70085", nil, "Red", ["07:00"])

      assert {:error, {:invalid_schedule, 0, :missing_stop}} =
               Headways.calculate_window([%{schedule | stop_id: nil}], window("07:00", "09:00"))

      assert {:error, {:mixed_direction_ids, [0, 1]}} =
               Headways.calculate_window(
                 [schedule, %{schedule | direction_id: 1}],
                 window("07:00", "09:00")
               )

      assert {:error, {:invalid_time_window, :not_a_fixed_window}} =
               Headways.calculate_window([schedule], window("08:00", "10:00"))

      assert {:error, {:invalid_time_window, :not_a_time_window}} =
               Headways.calculate_window([schedule], {local("07:00"), local("09:00")})
    end
  end

  describe "calculate_window/2 with a ScheduleGroup" do
    test "returns a single snapshot for the group, ignoring order and out-of-window departures" do
      group = schedule_group(["07:25", "07:00", "06:55", "07:10", "09:00"])

      assert {:ok,
              %Snapshot{
                stop_id: "place-coecl",
                direction_id: 0,
                route_ids: ["Green-B", "Green-D"],
                result: {:ok, {10, 15}},
                window: returned
              }} = Headways.calculate_window(group, window("07:00", "09:00"))

      assert returned == window("07:00", "09:00")
    end

    test "returns group validation errors before time window errors" do
      group = schedule_group(["07:00", "07:10"])

      assert {:error, {:invalid_group, {:invalid_field, :route_ids}}} =
               Headways.calculate_window(%{group | route_ids: []}, window("07:00", "09:00"))

      assert {:error, {:invalid_group, {:invalid_field, :direction_id}}} =
               Headways.calculate_window(%{group | direction_id: 2}, window("08:00", "10:00"))

      assert {:error, {:invalid_time_window, :not_a_fixed_window}} =
               Headways.calculate_window(group, window("08:00", "10:00"))
    end

    test "rejects a group with no departures" do
      assert {:error, {:invalid_group, {:invalid_field, :departure_times}}} =
               Headways.calculate_window(schedule_group([]), window("07:00", "09:00"))
    end
  end

  describe "calculate_day/2 with a Schedule list" do
    test "returns a snapshot per result key for every fixed window" do
      schedules =
        departures("70085", "place-jfk", "Red", [
          "05:00",
          "05:15",
          "05:25",
          "07:00",
          "07:06",
          "07:15"
        ])

      assert {:ok, snapshots} = Headways.calculate_day(schedules, @service_day)

      assert length(snapshots) == 20

      assert Enum.map(snapshots, & &1.window) |> Enum.uniq() ==
               Headways.time_windows(@service_day)

      assert [
               {"70085", {:ok, {10, 15}}},
               {"place-jfk", {:ok, {10, 15}}},
               {"70085", {:ok, {6, 9}}},
               {"place-jfk", {:ok, {6, 9}}},
               {"70085", {:error, :no_service}} | _
             ] = Enum.map(snapshots, &{&1.stop_id, &1.result})
    end

    test "matches calculate_window/2 for every time window" do
      schedules =
        departures("70085", "place-jfk", "Red", ["06:55", "07:00", "08:59", "09:00", "23:50"]) ++
          departures("70095", "place-jfk", "Red", ["07:02", "07:20", "21:00"])

      {:ok, day} = Headways.calculate_day(schedules, @service_day)

      by_window =
        Enum.flat_map(Headways.time_windows(@service_day), fn window ->
          {:ok, snapshots} = Headways.calculate_window(schedules, window)
          snapshots
        end)

      assert day == by_window
    end

    test "includes post-midnight departures in the last window of the service day" do
      schedules =
        departures("70085", nil, "Red", ["23:50"]) ++
          [
            departure("70085", nil, "Red", "2026-10-01 00:05:00"),
            departure("70085", nil, "Red", "2026-10-01 00:31:00"),
            departure("70085", nil, "Red", "2026-10-01 03:00:00")
          ]

      assert {:ok, snapshots} = Headways.calculate_day(schedules, @service_day)
      assert %Snapshot{result: {:ok, {15, 26}}} = List.last(snapshots)
    end

    test "measures intervals across the daylight saving fall-back transition" do
      schedules = [
        departure_at("70085", ~U[2026-11-01 05:45:00Z]),
        departure_at("70085", ~U[2026-11-01 05:50:00Z]),
        departure_at("70085", ~U[2026-11-01 06:05:00Z])
      ]

      assert {:ok, snapshots} = Headways.calculate_day(schedules, ~D[2026-10-31])
      last = List.last(snapshots)

      assert last.result == {:ok, {5, 15}}
      assert DateTime.compare(last.window.end_time, ~U[2026-11-01 08:00:00Z]) == :eq
    end

    test "returns no snapshots for an empty schedule list" do
      assert {:ok, []} = Headways.calculate_day([], @service_day)
    end

    test "returns schedule validation errors" do
      assert {:error, {:invalid_schedule, 0, :not_a_schedule}} =
               Headways.calculate_day([%{stop_id: "70085"}], @service_day)
    end
  end

  describe "calculate_day/2 with a ScheduleGroup" do
    test "returns one snapshot per fixed window, matching calculate_window/2" do
      group = schedule_group(["05:00", "05:15", "05:25", "07:00", "07:06", "07:15"])

      assert {:ok, snapshots} = Headways.calculate_day(group, @service_day)

      assert Enum.map(snapshots, & &1.window) == Headways.time_windows(@service_day)
      assert Enum.all?(snapshots, &(&1.stop_id == "place-coecl"))
      assert Enum.all?(snapshots, &(&1.route_ids == ["Green-B", "Green-D"]))

      assert [{:ok, {10, 15}}, {:ok, {6, 9}}, {:error, :no_service} | _] =
               Enum.map(snapshots, & &1.result)

      assert snapshots ==
               Enum.map(Headways.time_windows(@service_day), fn window ->
                 {:ok, snapshot} = Headways.calculate_window(group, window)
                 snapshot
               end)
    end

    test "returns group validation errors" do
      group = schedule_group(["07:00", "07:10"])

      assert {:error, {:invalid_group, {:invalid_field, :stop_id}}} =
               Headways.calculate_day(%{group | stop_id: nil}, @service_day)

      assert {:error, {:invalid_group, {:invalid_field, :departure_times}}} =
               Headways.calculate_day(
                 %{group | departure_times: [~N[2026-09-30 07:00:00]]},
                 @service_day
               )
    end
  end

  describe "time_windows/1" do
    test "returns contiguous America/New_York windows for the service day" do
      windows = Headways.time_windows(@service_day)

      assert Enum.map(windows, &DateTime.to_time(&1.start_time)) ==
               [~T[03:00:00], ~T[07:00:00], ~T[09:00:00], ~T[11:00:00], ~T[13:00:00]] ++
                 [~T[15:00:00], ~T[17:00:00], ~T[19:00:00], ~T[21:00:00], ~T[23:00:00]]

      assert Enum.all?(windows, &(&1.start_time.time_zone == "America/New_York"))
      assert List.last(windows).end_time.day == 1

      for [previous, next] <- Enum.chunk_every(windows, 2, 1, :discard) do
        assert DateTime.compare(previous.end_time, next.start_time) == :eq
      end
    end
  end

  defp departures(stop_id, parent_stop_id, route_id, times, trip_prefix \\ "trip") do
    times
    |> Enum.with_index()
    |> Enum.map(fn {time, index} ->
      %{
        departure(stop_id, parent_stop_id, route_id, "2026-09-30 #{pad(time)}")
        | trip_id: "#{trip_prefix}-#{route_id}-#{index}"
      }
    end)
  end

  defp departure(stop_id, parent_stop_id, route_id, naive) do
    %Schedule{
      trip_id: "trip-#{naive}",
      stop_id: stop_id,
      parent_stop_id: parent_stop_id,
      route_id: route_id,
      direction_id: 0,
      departure_time:
        DateTime.from_naive!(
          NaiveDateTime.from_iso8601!(naive),
          "America/New_York",
          Tz.TimeZoneDatabase
        )
    }
  end

  defp departure_at(stop_id, utc) do
    %Schedule{
      trip_id: "trip-#{DateTime.to_unix(utc)}",
      stop_id: stop_id,
      route_id: "Red",
      direction_id: 0,
      departure_time: utc
    }
  end

  defp schedule_group(times) do
    %ScheduleGroup{
      stop_id: "place-coecl",
      direction_id: 0,
      route_ids: ["Green-B", "Green-D"],
      departure_times: Enum.map(times, &local/1)
    }
  end

  defp window(start_time, end_time) do
    %TimeWindow{start_time: local(start_time), end_time: local(end_time)}
  end

  defp local(time), do: TimeWindow.local_datetime(@service_day, Time.from_iso8601!(pad(time)))

  defp pad(time) when byte_size(time) == 5, do: time <> ":00"
  defp pad(time), do: time
end
