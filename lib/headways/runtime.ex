defmodule Headways.Runtime do
  @moduledoc """
  The optional managed runtime. It coordinates schedule refreshes through a
  `Headways.ScheduleProvider` and serves calculated headways from ETS.

  Provider calls and calculations run in a supervised task, separately from the
  cache owner. Lookups read ETS directly, and never invoke the provider or wait
  for a refresh. Stale values are returned for at most two hours.

  Telemetry events are emitted as `[:headways, :refresh, :success]`,
  `[:headways, :refresh, :failure]`, and `[:headways, :refresh, :skipped]`.
  Each event includes a `:duration` measurement in milliseconds and metadata
  containing the provider and schedule version. Failures also include
  `:stage` (`:provider`, `:calculation`, or `:worker`) and `:category`
  (`:unavailable`, `:invalid_data`, `:crash`, or `:timeout`).
  """

  use Supervisor

  alias Headways.{Query, ScheduleProvider, TimeWindow}
  alias Headways.Runtime.{Cache, Lookup}

  @type option ::
          {:schedule_provider, ScheduleProvider.t()}
          | {:refresh, boolean()}
          | {:refresh_interval, timeout()}
          | {:refresh_timeout, timeout()}
          | {:now, (-> DateTime.t())}

  @type get_option :: {:time, DateTime.t()}
  @type get_error ::
          Headways.Validation.query_error()
          | :ambiguous_routes
          | :insufficient_departures
          | {:invalid_option, :time, term()}
          | {:invalid_options, :not_a_list}
          | :no_service
          | :not_loaded
          | :unavailable

  @type get_result ::
          {:ok, Headways.Range.t()} | {:stale, Headways.Range.t()} | {:error, get_error()}
  @type ranges_by_route :: %{String.t() => Headways.Range.t()}
  @type get_all_result ::
          {:ok, ranges_by_route()} | {:stale, ranges_by_route()} | {:error, get_error()}

  @type status :: %{
          load_state: :not_loaded | :loaded,
          refreshing?: boolean(),
          last_published_at: DateTime.t() | nil,
          applied_version: String.t() | :unknown | nil,
          pending_version: String.t() | :unknown | nil,
          source_retrieved_at: DateTime.t() | nil,
          consecutive_failures: non_neg_integer(),
          coverage: [TimeWindow.t()]
        }

  @spec start_link([option()]) :: Supervisor.on_start()
  def start_link(opts) when is_list(opts) do
    provider = Keyword.fetch!(opts, :schedule_provider)
    validate_provider!(provider)
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    children = [
      {Task.Supervisor, name: Headways.Runtime.TaskSupervisor},
      {Cache, opts}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @spec get(Query.t(), [get_option()]) :: get_result()
  def get(query, opts \\ []), do: Lookup.get(query, opts)

  @spec get_all(String.t(), Headways.Schedule.direction_id(), [get_option()]) :: get_all_result()
  def get_all(parent_stop_id, direction_id, opts \\ []),
    do: Lookup.get_all(parent_stop_id, direction_id, opts)

  @doc "Requests a refresh. Concurrent requests are coalesced into at most one follow-up."
  @spec refresh() :: :ok
  def refresh, do: Cache.refresh()

  @spec status() :: status()
  def status, do: Cache.status()

  defp validate_provider!({module, opts}) when is_atom(module) and is_list(opts),
    do: validate_provider!(module)

  defp validate_provider!(module) when is_atom(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :load, 2) do
      :ok
    else
      raise ArgumentError,
            "#{inspect(module)} does not implement the Headways.ScheduleProvider behaviour"
    end
  end

  defp validate_provider!(other) do
    raise ArgumentError,
          ":schedule_provider must be a module or {module, opts}, got: #{inspect(other)}"
  end
end
