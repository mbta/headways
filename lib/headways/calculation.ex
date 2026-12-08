defmodule Headways.Calculation do
  @moduledoc """
  The headway calculation policy shared by `Headways.calculate_day/2` and
  `Headways.calculate_window/2`, so both produce identical results for the same
  schedules and effective window.

  Inputs are assumed to have passed `Headways.Validation`.

  ## Policy

    1. Schedules are grouped into result keys:
       * one child platform entry per `stop_id`, merging every route
         departing from that platform;
       * one parent station entry per `parent_stop_id`, merging every route
         at that station (e.g. a combined Green Line headway), plus one entry
         per route when more than one route is present (e.g. `"Green-D"`).
    2. Duplicate records (same `trip_id` and departure instant) are dropped.
    3. Only departures within the half-open window `[start_time, end_time)`
       are used. A departure at exactly a boundary belongs to the later window.
    4. Intervals are computed between consecutive departures as absolute
       instants (so daylight saving transitions are handled), rounded to the
       nearest whole minute, with a floor of `min_headway/0` minutes.
    5. The range is the `{min, max}` of those intervals. No departures in the
       window gives `{:error, :no_service}`; a single departure gives
       `{:error, :insufficient_departures}`.
  """

  alias Headways.{Schedule, Snapshot, TimeWindow}

  @min_headway 1

  @typep group :: %{
           stop_id: String.t(),
           direction_id: Schedule.direction_id(),
           route_ids: [String.t()],
           departures: [DateTime.t()]
         }

  @doc "The minimum headway, in minutes, reported for any interval."
  @spec min_headway() :: pos_integer()
  def min_headway, do: @min_headway

  @doc """
  Calculates one `Headways.Snapshot` per result key for each of `windows`.
  Snapshots are ordered by window, then by `stop_id` and `route_ids`.
  """
  @spec calculate([Schedule.t()], [TimeWindow.t()]) :: [Snapshot.t()]
  def calculate(schedules, windows) do
    groups = group(schedules)

    for window <- windows, group <- groups do
      %Snapshot{
        stop_id: group.stop_id,
        direction_id: group.direction_id,
        route_ids: group.route_ids,
        window: window,
        result: headway(group.departures, window)
      }
    end
  end

  @doc """
  Calculates the headway range for `departures` within `window`. Departures
  may be in any order and may fall outside `window`.
  """
  @spec headway([DateTime.t()], TimeWindow.t()) :: Snapshot.result()
  def headway(departures, %TimeWindow{} = window) do
    departures
    |> Enum.filter(&TimeWindow.contains?(window, &1))
    |> Enum.sort(DateTime)
    |> case do
      [] ->
        {:error, :no_service}

      [_] ->
        {:error, :insufficient_departures}

      times ->
        times
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(fn [t1, t2] -> interval_minutes(t1, t2) end)
        |> Enum.min_max()
        |> then(&{:ok, &1})
    end
  end

  @spec interval_minutes(DateTime.t(), DateTime.t()) :: pos_integer()
  defp interval_minutes(t1, t2) do
    seconds = DateTime.diff(t2, t1, :second)
    max(div(seconds + 30, 60), @min_headway)
  end

  @spec group([Schedule.t()]) :: [group()]
  defp group(schedules) do
    platform_groups =
      schedules
      |> Enum.reject(&is_nil(&1.stop_id))
      |> Enum.group_by(& &1.stop_id)
      |> Enum.map(fn {stop_id, stop_schedules} -> build_group(stop_id, stop_schedules) end)

    station_groups =
      schedules
      |> Enum.reject(&is_nil(&1.parent_stop_id))
      |> Enum.group_by(& &1.parent_stop_id)
      |> Enum.flat_map(fn {parent_stop_id, station_schedules} ->
        station_groups(parent_stop_id, station_schedules)
      end)

    Enum.sort_by(platform_groups ++ station_groups, &{&1.stop_id, &1.route_ids})
  end

  @spec station_groups(String.t(), [Schedule.t(), ...]) :: [group()]
  defp station_groups(parent_stop_id, schedules) do
    combined = build_group(parent_stop_id, schedules)

    case combined.route_ids do
      [_] ->
        [combined]

      _ ->
        per_route =
          schedules
          |> Enum.group_by(& &1.route_id)
          |> Enum.map(fn {_route_id, route_schedules} ->
            build_group(parent_stop_id, route_schedules)
          end)

        [combined | per_route]
    end
  end

  @spec build_group(String.t(), [Schedule.t(), ...]) :: group()
  defp build_group(stop_id, [%Schedule{direction_id: direction_id} | _] = schedules) do
    %{
      stop_id: stop_id,
      direction_id: direction_id,
      route_ids: schedules |> Enum.map(& &1.route_id) |> Enum.uniq() |> Enum.sort(),
      departures:
        schedules
        |> Enum.uniq_by(&{&1.trip_id, DateTime.to_unix(&1.departure_time, :microsecond)})
        |> Enum.map(& &1.departure_time)
    }
  end
end
