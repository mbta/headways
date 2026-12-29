defmodule Headways.ValidationTest do
  use ExUnit.Case, async: true

  alias Headways.{Schedule, ScheduleGroup, TimeWindow, Validation}

  describe "validate_schedules/1" do
    test "accepts an empty list" do
      assert :ok = Validation.validate_schedules([])
    end

    test "accepts a schedule with only a stop_id or only a parent_stop_id" do
      assert :ok = Validation.validate_schedules([schedule(stop_id: "70085")])
      assert :ok = Validation.validate_schedules([schedule(parent_stop_id: "place-jfk")])
    end

    test "accepts a schedule with both a stop_id and a parent_stop_id" do
      assert :ok =
               Validation.validate_schedules([
                 schedule(stop_id: "70085", parent_stop_id: "place-jfk")
               ])
    end

    test "rejects a schedule with neither a stop_id nor a parent_stop_id" do
      assert {:error, {:invalid_schedule, 1, :missing_stop}} =
               Validation.validate_schedules([schedule(stop_id: "70085"), schedule([])])
    end
  end

  describe "validate_schedules/1 field checks" do
    test "rejects elements that are not schedules" do
      assert {:error, {:invalid_schedule, 0, :not_a_schedule}} =
               Validation.validate_schedules([%{stop_id: "70085"}])
    end

    test "rejects missing or mistyped fields" do
      for {field, value} <- [
            trip_id: nil,
            trip_id: "",
            route_id: :red,
            direction_id: 2,
            departure_time: ~N[2026-09-30 08:00:00],
            departure_time: nil,
            stop_id: 70_085,
            parent_stop_id: ""
          ] do
        assert {:error, {:invalid_schedule, 0, {:invalid_field, ^field}}} =
                 Validation.validate_schedules([schedule([{:stop_id, "70085"}, {field, value}])])
      end
    end

    test "rejects schedules in more than one direction" do
      assert {:error, {:mixed_direction_ids, [0, 1]}} =
               Validation.validate_schedules([
                 schedule(stop_id: "70085", direction_id: 1),
                 schedule(stop_id: "70085", direction_id: 0)
               ])
    end

    test "reports invalid records before mixed directions" do
      assert {:error, {:invalid_schedule, 1, :missing_stop}} =
               Validation.validate_schedules([
                 schedule(stop_id: "70085", direction_id: 1),
                 schedule(direction_id: 0)
               ])
    end
  end

  describe "validate_time_window/1" do
    test "accepts every fixed window, in any time zone" do
      for date <- [~D[2026-09-30], ~D[2026-03-07], ~D[2026-10-31]],
          window <- Headways.time_windows(date) do
        assert :ok = Validation.validate_time_window(window)

        assert :ok =
                 Validation.validate_time_window(%TimeWindow{
                   start_time: DateTime.shift_zone!(window.start_time, "Etc/UTC"),
                   end_time: DateTime.shift_zone!(window.end_time, "Etc/UTC")
                 })
      end
    end

    test "rejects windows that are not fixed windows" do
      for {start_time, end_time} <- [
            {~U[2026-09-30 12:00:00Z], ~U[2026-09-30 14:00:00Z]},
            {~U[2026-09-30 11:00:00Z], ~U[2026-09-30 15:00:00Z]},
            {~U[2026-09-30 07:00:00Z], ~U[2026-09-30 10:00:00Z]}
          ] do
        assert {:error, {:invalid_time_window, :not_a_fixed_window}} =
                 Validation.validate_time_window(%TimeWindow{
                   start_time: start_time,
                   end_time: end_time
                 })
      end
    end

    test "rejects windows that do not end after they start" do
      assert {:error, {:invalid_time_window, :end_not_after_start}} =
               Validation.validate_time_window(%TimeWindow{
                 start_time: ~U[2026-09-30 13:00:00Z],
                 end_time: ~U[2026-09-30 11:00:00Z]
               })
    end

    test "rejects values that are not time windows" do
      for value <- [
            nil,
            %{start_time: ~U[2026-09-30 11:00:00Z], end_time: ~U[2026-09-30 13:00:00Z]},
            %TimeWindow{start_time: ~N[2026-09-30 07:00:00], end_time: ~N[2026-09-30 09:00:00]}
          ] do
        assert {:error, {:invalid_time_window, :not_a_time_window}} =
                 Validation.validate_time_window(value)
      end
    end
  end

  test "validate_query/1 accepts both query shapes" do
    assert :ok = Validation.validate_query(%{stop_id: "70085"})

    assert :ok =
             Validation.validate_query(%{
               parent_stop_id: "place-jfk",
               direction_id: 0,
               route_ids: ["Red"]
             })
  end

  describe "validate_query/1" do
    test "rejects unrecognized shapes" do
      for query <- [
            %{},
            %{parent_stop_id: "place-jfk"},
            %{stop_id: "70085", direction_id: 0},
            %{parent_stop_id: "place-jfk", direction_id: 0, route_ids: ["Red"], extra: true},
            "70085"
          ] do
        assert {:error, {:invalid_query, :unrecognized_shape}} = Validation.validate_query(query)
      end
    end

    test "rejects invalid fields" do
      parent = %{parent_stop_id: "place-jfk", direction_id: 0, route_ids: ["Red"]}

      assert {:error, {:invalid_query, {:invalid_field, :stop_id}}} =
               Validation.validate_query(%{stop_id: 70_085})

      assert {:error, {:invalid_query, {:invalid_field, :parent_stop_id}}} =
               Validation.validate_query(%{parent | parent_stop_id: nil})

      assert {:error, {:invalid_query, {:invalid_field, :direction_id}}} =
               Validation.validate_query(%{parent | direction_id: 2})

      assert {:error, {:invalid_query, {:invalid_field, :route_ids}}} =
               Validation.validate_query(%{parent | route_ids: []})

      assert {:error, {:invalid_query, {:invalid_field, :route_ids}}} =
               Validation.validate_query(%{parent | route_ids: [:red]})
    end
  end

  describe "validate_group/1" do
    test "accepts a well-formed group" do
      assert :ok = Validation.validate_group(group())
    end

    test "rejects missing or mistyped fields" do
      for {field, value} <- [
            stop_id: nil,
            stop_id: "",
            stop_id: 70_085,
            direction_id: 2,
            direction_id: nil,
            route_ids: [],
            route_ids: "Red",
            route_ids: [:red],
            departure_times: nil,
            departure_times: [],
            departure_times: [~N[2026-09-30 08:00:00]],
            departure_times: [~U[2026-09-30 12:04:00Z], "08:10"]
          ] do
        assert {:error, {:invalid_group, {:invalid_field, ^field}}} =
                 Validation.validate_group(Map.put(group(), field, value))
      end
    end

    test "reports the first invalid field" do
      assert {:error, {:invalid_group, {:invalid_field, :stop_id}}} =
               Validation.validate_group(%{group() | stop_id: nil, route_ids: []})
    end
  end

  defp group do
    %ScheduleGroup{
      stop_id: "place-jfk",
      direction_id: 0,
      route_ids: ["Red"],
      departure_times: [~U[2026-09-30 12:04:00Z], ~U[2026-09-30 12:10:00Z]]
    }
  end

  defp schedule(fields) do
    struct!(
      %Schedule{
        trip_id: "trip-1",
        route_id: "Red",
        direction_id: 0,
        departure_time: ~U[2026-09-30 12:04:00Z]
      },
      fields
    )
  end
end
