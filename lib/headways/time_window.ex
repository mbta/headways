defmodule Headways.TimeWindow do
  @moduledoc """
  A fixed time window that divides a service day, such as 07:00–09:00.
  Headways are calculated per window.

  Window boundaries are fixed wall-clock times (see `window_boundaries/0`), but
  each `TimeWindow` holds specific `DateTime` instants in `America/New_York` for
  a particular service date. It is not a rolling window relative to the current
  time. `Headways.calculate_window/2` uses it, and every `Headways.Snapshot`
  stores one.

  The first and last windows of a service day may be longer than two hours, and
  the last window ends after midnight on the following calendar day (see
  `Headways.Schedule` for service-day rollover rules). Windows are half-open: a
  time `t` is within a window when `start_time <= t < end_time`.
  """

  @enforce_keys [:start_time, :end_time]
  defstruct [:start_time, :end_time]

  @type t :: %__MODULE__{
          start_time: DateTime.t(),
          end_time: DateTime.t()
        }

  @time_zone_eastern "America/New_York"
  @service_boundary ~T[03:00:00]
  @window_boundaries [~T[07:00:00], ~T[09:00:00], ~T[11:00:00], ~T[13:00:00], ~T[15:00:00]] ++
                       [~T[17:00:00], ~T[19:00:00], ~T[21:00:00], ~T[23:00:00]]

  @doc "Time that a service day starts on its service date and ends on the following calendar day."
  @spec service_boundary() :: Time.t()
  def service_boundary, do: @service_boundary

  @doc """
  The wall-clock time boundaries between time windows within a service day,
  in chronological order, excluding `service_start` and `service_end`.
  """
  @spec window_boundaries() :: [Time.t()]
  def window_boundaries, do: @window_boundaries

  @spec time_windows(Date.t()) :: [t()]
  def time_windows(%Date{} = service_day) do
    service_boundary = service_boundary()

    boundaries =
      [local_datetime(service_day, service_boundary)] ++
        Enum.map(window_boundaries(), &local_datetime(service_day, &1)) ++
        [local_datetime(Date.add(service_day, 1), service_boundary)]

    boundaries
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [start_time, end_time] ->
      %__MODULE__{start_time: start_time, end_time: end_time}
    end)
  end

  @doc """
  Returns the fixed window from `time_windows/1` with the same
  boundary instants as `time_window`, or `nil` if there is none. Boundaries are
  compared as absolute instants, so a window given in UTC matches its
  `America/New_York` equivalent.
  """
  @spec normalize_window(t()) :: t() | nil
  def normalize_window(%__MODULE__{start_time: start_time, end_time: end_time}) do
    local_start = to_local(start_time)

    # The service date is the local start date, except for the post-midnight portion of a day.
    service_date =
      if Time.compare(DateTime.to_time(local_start), @service_boundary) == :lt,
        do: Date.add(DateTime.to_date(local_start), -1),
        else: DateTime.to_date(local_start)

    Enum.find(time_windows(service_date), fn window ->
      DateTime.compare(window.start_time, start_time) == :eq and
        DateTime.compare(window.end_time, end_time) == :eq
    end)
  end

  @doc "Whether `datetime` is within the half-open window `[start_time, end_time)`."
  @spec contains?(t(), DateTime.t()) :: boolean()
  def contains?(%__MODULE__{start_time: start_time, end_time: end_time}, %DateTime{} = datetime) do
    DateTime.compare(datetime, start_time) != :lt and DateTime.compare(datetime, end_time) == :lt
  end

  @doc "Shifts `datetime` into `America/New_York`."
  @spec to_local(DateTime.t()) :: DateTime.t()
  def to_local(%DateTime{} = datetime) do
    DateTime.shift_zone!(datetime, @time_zone_eastern, time_zone_database())
  end

  @doc false
  @spec local_datetime(Date.t(), Time.t()) :: DateTime.t()
  def local_datetime(%Date{} = date, %Time{} = time) do
    # Resolves a wall-clock `time` on `date` to a `DateTime` in `time_zone/0`.
    # Uses the application's configured time zone database, or
    # `Tz.TimeZoneDatabase` if only Elixir's default UTC-only database is
    # configured, so callers do not need to configure one.

    case DateTime.new(date, time, @time_zone_eastern, time_zone_database()) do
      {:ok, datetime} ->
        datetime

      # Time happens twice b/c of daylight saving fall back (ambiguous time)
      {:ambiguous, first, _second} ->
        first

      # Time is skipped b/c of daylight saving spring forward (gap)
      {:gap, _before, after_gap} ->
        after_gap

      {:error, reason} ->
        raise ArgumentError, "cannot resolve #{@time_zone_eastern} time: #{inspect(reason)}"
    end
  end

  @spec time_zone_database() :: Calendar.time_zone_database()
  defp time_zone_database do
    case Calendar.get_time_zone_database() do
      Calendar.UTCOnlyTimeZoneDatabase -> Tz.TimeZoneDatabase
      database -> database
    end
  end
end
