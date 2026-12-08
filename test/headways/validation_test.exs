defmodule Headways.ValidationTest do
  use ExUnit.Case, async: true

  alias Headways.{Schedule, TimeWindow, Validation}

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

  test "validate_time_window/1 accepts a time window" do
    window = %TimeWindow{
      start_time: ~U[2026-09-30 11:00:00Z],
      end_time: ~U[2026-09-30 13:00:00Z]
    }

    assert :ok = Validation.validate_time_window(window)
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
