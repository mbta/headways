defmodule Headways.Runtime.Cache do
  @moduledoc false

  # Owns the ETS table: coordinates refreshes, publishes and cleans up results.
  # Rows are `{:meta, meta}`, `{:now, clock}`, `{stop_id, snapshots}` for child
  # platforms and `{{stop_id, direction_id}, snapshots}` for parent stations.

  use GenServer

  alias Headways.{Runtime, Schedule, ScheduleProvider, Snapshot}
  alias Headways.Runtime.Loader

  @typedoc "A child platform stop ID, or a parent station stop ID and direction."
  @type key :: String.t() | {String.t(), Schedule.direction_id()}

  @type meta :: %{
          last_published_at: DateTime.t() | nil,
          applied_version: Loader.version(),
          pending_version: Loader.version(),
          superseded_at: DateTime.t() | nil,
          source_retrieved_at: DateTime.t() | nil,
          consecutive_failures: non_neg_integer(),
          coverage: [Headways.TimeWindow.t()]
        }

  @typep state :: %{
           provider: {module(), keyword()},
           interval: timeout(),
           timeout: timeout(),
           task: Task.t() | nil,
           started_at: integer() | nil,
           follow_up?: boolean()
         }

  @typep refresh_result :: Loader.result() | {:error, :worker, :crash | :timeout}

  @table __MODULE__
  @task_supervisor Headways.Runtime.TaskSupervisor
  @refresh_interval :timer.hours(1)
  @refresh_timeout :timer.minutes(2)
  @stale_max_age_seconds 2 * 60 * 60

  @initial_meta %{
    last_published_at: nil,
    applied_version: nil,
    pending_version: nil,
    superseded_at: nil,
    source_retrieved_at: nil,
    consecutive_failures: 0,
    coverage: []
  }

  @spec start_link([Runtime.option()]) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec refresh() :: :ok
  def refresh, do: GenServer.call(__MODULE__, :refresh)

  @spec status() :: Runtime.status()
  def status, do: GenServer.call(__MODULE__, :status)

  # Readers, safe to call from any process

  @spec meta() :: meta()
  def meta, do: :ets.lookup_element(@table, :meta, 2)

  @spec now() :: DateTime.t()
  def now, do: :ets.lookup_element(@table, :now, 2).()

  @spec stale_max_age_seconds() :: pos_integer()
  def stale_max_age_seconds, do: @stale_max_age_seconds

  @spec entries(key()) :: [Snapshot.t()]
  def entries(key) do
    case :ets.lookup(@table, key) do
      [{^key, entries}] -> entries
      [] -> []
    end
  end

  @impl true
  def init(opts) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    clock = Keyword.get(opts, :now, &DateTime.utc_now/0)
    :ets.insert(@table, [{:meta, @initial_meta}, {:now, clock}])

    state = %{
      provider: provider(Keyword.fetch!(opts, :schedule_provider)),
      interval: Keyword.get(opts, :refresh_interval, @refresh_interval),
      timeout: Keyword.get(opts, :refresh_timeout, @refresh_timeout),
      task: nil,
      started_at: nil,
      follow_up?: false
    }

    if Keyword.get(opts, :refresh, true), do: send(self(), :refresh_due)

    {:ok, state}
  end

  @impl true
  def handle_call(:refresh, _from, state), do: {:reply, :ok, start_refresh(state)}

  def handle_call(:status, _from, state) do
    meta = meta()

    status =
      meta
      |> Map.delete(:superseded_at)
      |> Map.put(:load_state, if(meta.last_published_at, do: :loaded, else: :not_loaded))
      |> Map.put(:refreshing?, state.task != nil)

    {:reply, status, state}
  end

  @impl true
  def handle_info(:refresh_due, state) do
    Process.send_after(self(), :refresh_due, state.interval)
    {:noreply, start_refresh(state)}
  end

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_refresh(state, result)}
  end

  def handle_info({:DOWN, ref, _, _, _}, %{task: %Task{ref: ref}} = state),
    do: {:noreply, finish_refresh(state, {:error, :worker, :crash})}

  def handle_info({:timeout, ref}, %{task: %Task{ref: ref} = task} = state) do
    Task.shutdown(task, :brutal_kill)
    {:noreply, finish_refresh(state, {:error, :worker, :timeout})}
  end

  # Timeouts of refreshes that already finished
  def handle_info({:timeout, _ref}, state), do: {:noreply, state}

  @spec provider(ScheduleProvider.t()) :: {module(), keyword()}
  defp provider({module, opts}), do: {module, opts}
  defp provider(module), do: {module, []}

  # Refresh coordination

  @spec start_refresh(state()) :: state()
  defp start_refresh(%{task: nil, provider: provider} = state) do
    cleanup()
    %{applied_version: version, coverage: coverage} = meta()
    now = now()
    interval = state.interval

    task =
      Task.Supervisor.async_nolink(@task_supervisor, fn ->
        Loader.load(provider, now, interval, version, coverage)
      end)

    Process.send_after(self(), {:timeout, task.ref}, state.timeout)
    %{state | task: task, started_at: System.monotonic_time()}
  end

  defp start_refresh(state), do: %{state | follow_up?: true}

  @spec finish_refresh(state(), refresh_result()) :: state()
  defp finish_refresh(%{provider: {module, _opts}} = state, result) do
    elapsed = System.monotonic_time() - state.started_at
    duration = System.convert_time_unit(elapsed, :native, :millisecond)
    {event, metadata} = apply_result(result, meta())

    :telemetry.execute(
      [:headways, :refresh, event],
      %{duration: duration},
      Map.put(metadata, :provider, module)
    )

    state = %{state | task: nil}

    if state.follow_up?,
      do: start_refresh(%{state | follow_up?: false}),
      else: state
  end

  # Publication: returns the telemetry event and metadata for a finished refresh.

  @spec apply_result(refresh_result(), meta()) :: {:success | :skipped | :failure, map()}
  defp apply_result({:published, published, rows}, _meta) do
    old_keys = Enum.map(data_rows(), &elem(&1, 0))
    meta = @initial_meta |> Map.merge(published) |> Map.put(:last_published_at, now())

    # A multi-object insert is atomic, so a key is never partially published.
    :ets.insert(@table, [{:meta, meta} | Map.to_list(rows)])
    Enum.each(old_keys -- Map.keys(rows), &:ets.delete(@table, &1))

    {:success, %{version: meta.applied_version}}
  end

  defp apply_result({:skipped, version}, meta) do
    put_meta(%{meta | pending_version: nil, superseded_at: nil, consecutive_failures: 0})
    {:skipped, %{version: version}}
  end

  # A newer version was detected but could not be published.
  defp apply_result({:error, stage, category, version}, meta) do
    meta =
      if is_binary(version) and is_binary(meta.applied_version) and
           version != meta.applied_version do
        %{meta | pending_version: version, superseded_at: meta.superseded_at || now()}
      else
        meta
      end

    apply_result({:error, stage, category}, meta)
  end

  defp apply_result({:error, stage, category}, meta) do
    put_meta(%{meta | consecutive_failures: meta.consecutive_failures + 1})
    {:failure, %{stage: stage, category: category, version: meta.applied_version}}
  end

  # Deletes windows that are too old to be used as stale fallback.
  @spec cleanup() :: true
  defp cleanup do
    cutoff = DateTime.to_unix(now()) - @stale_max_age_seconds
    keep? = &(DateTime.to_unix(&1.end_time) >= cutoff)

    for {key, entries} <- data_rows() do
      case Enum.filter(entries, &keep?.(&1.window)) do
        [] -> :ets.delete(@table, key)
        kept -> :ets.insert(@table, {key, kept})
      end
    end

    meta = meta()
    put_meta(%{meta | coverage: Enum.filter(meta.coverage, keep?)})
  end

  @spec data_rows() :: [{key(), [Snapshot.t()]}]
  defp data_rows,
    do: for({key, _} = row <- :ets.tab2list(@table), key not in [:meta, :now], do: row)

  @spec put_meta(meta()) :: true
  defp put_meta(meta), do: :ets.insert(@table, {:meta, meta})
end
