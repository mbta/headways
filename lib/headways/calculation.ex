defmodule Headways.Calculation do
  @moduledoc """
  The headway calculation policy shared by `Headways.calculate_day/2` and
  `Headways.calculate_window/2`, so both produce identical results for the same
  schedules and fixed window.

  Inputs are validated before calculation. A caller-defined `Headways.ScheduleGroup`
  bypasses schedule grouping and must contain deduplicated departures.

  ## Policy

    1. Schedules are grouped into result keys:
       * one child platform entry per `stop_id` and `route_id` pair. Routes
         sharing a platform are not merged;
       * one parent station entry per `parent_stop_id`, merging every route
         at that station (e.g. a combined Green Line headway). No per-route
         entries are added; to get them, supply each route's schedules
         separately.

       A record with no `stop_id` does not contribute to platform entries, and
       one with no `parent_stop_id` does not contribute to station entries.
    2. Duplicate records (same `trip_id` and departure instant) are dropped.
    3. Only departures within the half-open window `[start_time, end_time)`
       are used. A departure at exactly a boundary belongs to the later window.
    4. Intervals are computed between consecutive departures as absolute
       instants (so daylight saving transitions are handled), rounded to the
       nearest whole minute and floored to `@min_headway`.
    5. The range is the `{min, max}` of those intervals. When they are equal,
       `max` is raised by one minute (e.g. `{5, 6}`). No departures in the
       window gives `{:error, :no_service}`; a single departure gives
       `{:error, :insufficient_departures}`.
  """

  alias Headways.{Range, Schedule, ScheduleGroup, Snapshot, TimeWindow, Validation}

  # The minimum headway, in minutes, reported for any interval.
  @min_headway 2

  @typedoc "Reasons that headway calculations can fail. All are input validation errors."
  @type calculate_error ::
          Validation.schedule_error() | Validation.time_window_error() | Validation.group_error()

  @doc "See `Headways.calculate_window/2` for usage."
  @spec calculate_window([Schedule.t()], TimeWindow.t()) ::
          {:ok, [Snapshot.t()]} | {:error, calculate_error()}
  @spec calculate_window(ScheduleGroup.t(), TimeWindow.t()) ::
          {:ok, Snapshot.t()} | {:error, calculate_error()}
  def calculate_window(schedules, time_window) when is_list(schedules) do
    with :ok <- Validation.validate_schedules(schedules),
         :ok <- Validation.validate_time_window(time_window) do
      {:ok, snapshots(group(schedules), [TimeWindow.normalize_window(time_window)])}
    end
  end

  def calculate_window(%ScheduleGroup{} = group, time_window) do
    with :ok <- Validation.validate_group(group),
         :ok <- Validation.validate_time_window(time_window) do
      {:ok, snapshot(group, TimeWindow.normalize_window(time_window))}
    end
  end

  @doc "See `Headways.calculate_day/2` for usage."
  @spec calculate_day([Schedule.t()] | ScheduleGroup.t(), Date.t()) ::
          {:ok, [Snapshot.t()]} | {:error, calculate_error()}
  def calculate_day(schedules, %Date{} = service_day) when is_list(schedules) do
    with :ok <- Validation.validate_schedules(schedules) do
      {:ok, snapshots(group(schedules), TimeWindow.time_windows(service_day))}
    end
  end

  def calculate_day(%ScheduleGroup{} = group, %Date{} = service_day) do
    with :ok <- Validation.validate_group(group) do
      {:ok, snapshots([group], TimeWindow.time_windows(service_day))}
    end
  end

  @spec snapshots([ScheduleGroup.t()], [TimeWindow.t()]) :: [Snapshot.t()]
  defp snapshots(groups, windows) do
    for window <- windows, group <- groups do
      snapshot(group, window)
    end
  end

  @spec snapshot(ScheduleGroup.t(), TimeWindow.t()) :: Snapshot.t()
  defp snapshot(group, window) do
    %Snapshot{
      stop_id: group.stop_id,
      direction_id: group.direction_id,
      route_ids: group.route_ids,
      window: window,
      result: do_calculation(group.departure_times, window)
    }
  end

  @doc """
  Calculates the headway range for `departures` within `window`. Departures
  may be in any order and may fall outside `window`.
  """
  @spec do_calculation([DateTime.t()], TimeWindow.t()) :: Snapshot.result()
  def do_calculation(departures, %TimeWindow{} = window) do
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
        |> normalize_interval()
        |> then(&{:ok, &1})
    end
  end

  @spec interval_minutes(DateTime.t(), DateTime.t()) :: pos_integer()
  defp interval_minutes(t1, t2) do
    seconds = DateTime.diff(t2, t1, :second)
    max(div(seconds + 30, 60), @min_headway)
  end

  @spec normalize_interval(Range.t()) :: Range.t()
  # Ensures that the interval has a minimum length of 1 minute
  defp normalize_interval({x, x}), do: {x, x + 1}
  defp normalize_interval({min, max}), do: {min, max}

  @spec group([Schedule.t()]) :: [ScheduleGroup.t()]
  defp group(schedules) do
    platform_groups =
      schedules
      |> Enum.reject(&is_nil(&1.stop_id))
      |> Enum.group_by(&{&1.stop_id, &1.route_id})
      |> Enum.map(fn {{stop_id, _route_id}, stop_schedules} ->
        build_group(stop_id, stop_schedules)
      end)

    station_groups =
      schedules
      |> Enum.reject(&is_nil(&1.parent_stop_id))
      |> Enum.group_by(& &1.parent_stop_id)
      |> Enum.map(fn {parent_stop_id, station_schedules} ->
        build_group(parent_stop_id, station_schedules)
      end)

    Enum.sort_by(platform_groups ++ station_groups, &{&1.stop_id, &1.route_ids})
  end

  @spec build_group(String.t(), [Schedule.t(), ...]) :: ScheduleGroup.t()
  defp build_group(stop_id, [%Schedule{direction_id: direction_id} | _] = schedules) do
    %ScheduleGroup{
      stop_id: stop_id,
      direction_id: direction_id,
      route_ids: schedules |> Enum.map(& &1.route_id) |> Enum.uniq() |> Enum.sort(),
      departure_times:
        schedules
        |> Enum.uniq_by(&{&1.trip_id, DateTime.to_unix(&1.departure_time, :microsecond)})
        |> Enum.map(& &1.departure_time)
    }
  end
end
