defmodule Headways.Runtime.Loader do
  @moduledoc false

  # Runs in the refresh worker task: asks the provider for schedules and turns
  # them into cache rows. Never touches ETS.

  alias Headways.{Calculation, Schedule, ScheduleProvider, Snapshot, TimeWindow}
  alias Headways.Runtime.Cache

  @typedoc "A schedule version, or `nil` when nothing has been published yet."
  @type version :: String.t() | :unknown | nil

  @typedoc "Details of a loaded dataset, stored alongside the published rows."
  @type metadata :: %{
          applied_version: version(),
          source_retrieved_at: DateTime.t() | nil,
          coverage: [TimeWindow.t()]
        }

  @type rows :: %{Cache.key() => [Snapshot.t()]}

  @type result ::
          {:published, metadata(), rows()}
          | {:skipped, version()}
          | {:error, :provider, :unavailable | :invalid_data}
          | {:error, :calculation, :invalid_data, version()}

  @doc """
  Loads schedules from the provider. Returns `{:skipped, version}` when the
  version is unchanged and already covers the loaded windows.
  """
  @spec load({module(), keyword()}, DateTime.t(), timeout(), version(), [TimeWindow.t()]) ::
          result()
  def load({module, opts}, now, refresh_interval, applied_version, covered) do
    request = request(now, refresh_interval)

    case module.load(request, opts) do
      {:ok, %{schedules: schedules} = data} when is_list(schedules) ->
        meta = %{
          applied_version: Map.get(data, :version, :unknown),
          source_retrieved_at: Map.get(data, :retrieved_at),
          coverage: Map.get(data, :coverage, request.windows)
        }

        if unchanged?(meta, applied_version, covered),
          do: {:skipped, meta.applied_version},
          else: calculate(groups(schedules), meta)

      {:error, _reason} ->
        {:error, :provider, :unavailable}

      _other ->
        {:error, :provider, :invalid_data}
    end
  end

  @spec request(DateTime.t(), timeout()) :: ScheduleProvider.request()
  defp request(now, refresh_interval) do
    local = TimeWindow.to_local(now)
    date = DateTime.to_date(local)

    today =
      if Time.before?(DateTime.to_time(local), TimeWindow.service_boundary()),
        do: Date.add(date, -1),
        else: date

    tomorrow = Date.add(today, 1)
    boundary = TimeWindow.local_datetime(tomorrow, TimeWindow.service_boundary())

    # Usually only the current service day is requested. The next one is added once
    # the boundary between them is at most two refresh intervals away, which leaves
    # two scheduled refreshes to load it before it starts. If they all fail, the new
    # service day has no data until a later refresh succeeds.
    dates =
      if DateTime.diff(boundary, now, :millisecond) <= 2 * refresh_interval,
        do: [today, tomorrow],
        else: [today]

    # Windows which have already ended are left out. The window in progress stays,
    # so the provider must still return all of its departures.
    windows =
      dates
      |> Enum.flat_map(&TimeWindow.time_windows/1)
      |> Enum.filter(&(DateTime.compare(&1.end_time, now) == :gt))

    %{service_dates: dates, windows: windows}
  end

  @spec unchanged?(metadata(), version(), [TimeWindow.t()]) :: boolean()
  defp unchanged?(%{applied_version: :unknown}, _applied_version, _covered), do: false

  defp unchanged?(meta, applied_version, covered) do
    meta.applied_version == applied_version and
      MapSet.subset?(
        MapSet.new(meta.coverage, &instants/1),
        MapSet.new(covered, &instants/1)
      )
  end

  @spec instants(TimeWindow.t()) :: {integer(), integer()}
  defp instants(window),
    do: {DateTime.to_unix(window.start_time), DateTime.to_unix(window.end_time)}

  # A provider returns either one schedule list or a list of discrete lists.
  @spec groups([Schedule.t()] | [[Schedule.t()]]) :: [[Schedule.t()]]
  defp groups([first | _] = groups) when is_list(first), do: groups
  defp groups(schedules), do: [schedules]

  @spec calculate([[Schedule.t()]], metadata()) :: result()
  defp calculate(groups, meta) do
    results =
      for group <- groups, window <- meta.coverage do
        Calculation.calculate_window(group, window)
      end

    if Enum.all?(results, &match?({:ok, _}, &1)) do
      snapshots = Enum.flat_map(results, fn {:ok, snapshots} -> snapshots end)
      {:published, meta, rows(snapshots, groups)}
    else
      {:error, :calculation, :invalid_data, meta.applied_version}
    end
  end

  # Child platform rows are keyed by stop ID, parent station rows also by direction.
  @spec rows([Snapshot.t()], [[Schedule.t()]]) :: rows()
  defp rows(snapshots, groups) do
    parents =
      for group <- groups, schedule <- group, into: MapSet.new() do
        schedule.parent_stop_id
      end

    snapshots
    |> Enum.uniq_by(&{&1.stop_id, &1.direction_id, &1.route_ids, &1.window})
    |> Enum.group_by(fn snapshot ->
      if snapshot.stop_id in parents,
        do: {snapshot.stop_id, snapshot.direction_id},
        else: snapshot.stop_id
    end)
  end
end
