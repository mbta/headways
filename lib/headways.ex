defmodule Headways do
  @moduledoc """
  Calculates rider-facing headway ranges ("trains every `low` to `high` minutes")
  from consumer-supplied schedules that are normalized into `Headways.Schedule` records.

  The result keys (platform/station, direction, routes) are derived from the
  supplied schedules, so callers choose what is calculated by filtering their
  input. For example, pass only `"Green-D"` departures to get D branch
  headways, or all Green Line branches to get a combined headway.
  """

  alias Headways.{Schedule, Snapshot, TimeWindow, Validation}

  @typedoc "Low and high headway in whole minutes. See `Headways.Range`."
  @type range :: Headways.Range.t()

  @typedoc "Reasons that headway calculations can fail. All are input validation errors."
  @type calculate_error :: Validation.schedule_error() | Validation.time_window_error()

  # To be removed - Hardcoded stub range for headway calculations
  @stub_range {7, 12}

  @doc """
  Calculates headways for one explicit effective time window.

  `schedules` is a list of normalized `Headways.Schedule` records for a single
  `direction_id`. Departures outside `time_window` are ignored, so callers may
  pass a full day of schedules. `time_window` must be one of the library's
  effective windows (see `Headways.TimeWindow`); calculating on demand uses the
  same absolute windows as a full-day calculation, never a rolling window
  starting at request time.

  The returned snapshot covers exactly `time_window` and contains one entry per
  child platform, and per parent station / route set, represented in
  `schedules`.

  ## Errors

  Inputs are validated before calculation with `Headways.Validation`:

    * `{:error, {:invalid_schedule, index, reason}}` - a schedule record is
      malformed (e.g. a `NaiveDateTime` departure time).
    * `{:error, {:mixed_direction_ids, direction_ids}}` - `schedules` contains
      more than one `direction_id`.
    * `{:error, {:invalid_time_window, reason}}` - `time_window` is not a
      valid effective window.

  A window with no or too few departures is **not** an error; it produces
  entries whose result is `{:error, :no_service}` or
  `{:error, :insufficient_departures}`.

  ## Examples

      window = %Headways.TimeWindow{
        start_time: DateTime.from_naive!(~N[2026-09-30 07:00:00], "America/New_York"),
        end_time: DateTime.from_naive!(~N[2026-09-30 09:00:00], "America/New_York")
      }

      schedules =
        my_app_schedules
        |> Enum.filter(&(&1.direction_id == 0))
        |> Enum.map(&MyApp.HeadwaysAdapter.to_headways_schedule/1)

      Headways.calculate_window(schedules, window)
      #=> {:ok, %Headways.Snapshot{stop_id: "70085", result: {:ok, {7, 12}}, ...}}

      Headways.calculate_window(northbound_and_southbound, window)
      #=> {:error, {:mixed_direction_ids, [0, 1]}}

  ## Stub behavior

  Currently runs the (stubbed) validations and returns a single
  `Headways.Snapshot` for `time_window`, taking `stop_id` (or
  `parent_stop_id` if `stop_id` is not set), `direction_id`, and `route_ids`
  from the first schedule. The result is always a hardcoded
  `{:ok, {7, 12}}`, or `{:error, :no_service}` with a `nil` `stop_id` when
  `schedules` is empty.
  """
  @spec calculate_window([Schedule.t()], TimeWindow.t()) ::
          {:ok, Snapshot.t()} | {:error, calculate_error()}
  def calculate_window(schedules, %TimeWindow{} = time_window) when is_list(schedules) do
    with :ok <- Validation.validate_schedules(schedules),
         :ok <- Validation.validate_time_window(time_window) do
      {:ok, stub_snapshot(schedules, time_window)}
    end
  end

  @doc """
  Calculates headways for every effective window represented in `schedules`
  for one service day.

  Window boundaries are resolved in `America/New_York`, so a time zone
  database must be configured (see `Headways.Schedule`).

  ## Errors
  See `#Headways.calculate_window/2` documentation for possible errors.

  ## Stub behavior

  Currently runs the (stubbed) schedule validation and returns one
  `Headways.Snapshot` per effective window of `service_day`, built the same way
  as `calculate_window/2`. Until service start and end are derived from the
  schedules, the first window starts at 03:00 on `service_day` and the last
  ends at 03:00 the following day.
  """
  @spec calculate_day([Schedule.t()], Date.t()) ::
          {:ok, [Snapshot.t()]} | {:error, Validation.schedule_error()}
  def calculate_day(schedules, %Date{} = service_day) when is_list(schedules) do
    with :ok <- Validation.validate_schedules(schedules) do
      {:ok, Enum.map(effective_windows(service_day), &stub_snapshot(schedules, &1))}
    end
  end

  @doc """
  Returns the effective `Headways.TimeWindow`s for `service_day`, in
  chronological order.

  These are the windows used by `calculate_day/2`, and the only windows
  accepted by `calculate_window/2`, so consumers can use this to pick a window
  to calculate on demand. Boundaries are resolved in `America/New_York` (see
  `Headways.TimeWindow.local_datetime/2`).
  """
  @spec effective_windows(Date.t()) :: [TimeWindow.t()]
  def effective_windows(%Date{} = service_day) do
    service_boundary = TimeWindow.service_boundary()

    boundaries =
      [TimeWindow.local_datetime(service_day, service_boundary)] ++
        Enum.map(TimeWindow.window_boundaries(), &TimeWindow.local_datetime(service_day, &1)) ++
        [TimeWindow.local_datetime(Date.add(service_day, 1), service_boundary)]

    boundaries
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [start_time, end_time] ->
      %TimeWindow{start_time: start_time, end_time: end_time}
    end)
  end

  # To be removed - stub implementation for snapshots
  @spec stub_snapshot([Schedule.t()], TimeWindow.t()) :: Snapshot.t()
  defp stub_snapshot([], time_window) do
    %Snapshot{stop_id: nil, window: time_window, result: {:error, :no_service}}
  end

  defp stub_snapshot([%Schedule{} = schedule | _], time_window) do
    %Snapshot{
      stop_id: schedule.stop_id || schedule.parent_stop_id,
      direction_id: schedule.direction_id,
      route_ids: [schedule.route_id],
      window: time_window,
      result: {:ok, @stub_range}
    }
  end
end
