defmodule Headways.Runtime do
  @moduledoc """
  The optional managed runtime. It coordinates schedule refreshes through a
  `Headways.ScheduleProvider` and serves calculated headways from a cache.

  Consumers normally use it through `Headways.start_link/1`, `Headways.get/2`,
  `Headways.get_all/3`, and `Headways.status/0`.

  ## Lookup results - `get` and `get_all` return:
    * `{:ok, value}`: a calculated value for the requested effective window,
      and no newer schedule version is waiting to be published. A failed
      refresh alone does not invalidate a value.
    * `{:stale, value}`: the value comes from a replaced schedule version. Or,
      when the requested window is missing because a refresh failed, it comes
      from an earlier window. Consumers choose whether to display it.
    * `{:error, :not_loaded}`: no dataset has been published yet.
    * `{:error, :unavailable}`: after the first publication, there is no
      matching value and no allowed stale fallback.
    * `{:error, :no_service}` / `{:error, :insufficient_departures}`:
      schedule coverage is complete but no range can be calculated. An earlier
      window is never used in place of these results.

  ## Stub behavior

  The runtime is currently a stub so consumers can integrate. `start_link/1`
  checks its options and starts a process, but never calls the provider.
  Lookups always return a hardcoded `{7, 12}` range.
  """

  use Agent

  alias Headways.{Query, ScheduleProvider, TimeWindow}

  # To be removed - hardcoded stub range for runtime lookups
  @stub_range {7, 12}

  @typedoc """
  Options for `start_link/1`.

    * `:schedule_provider` (required): a `Headways.ScheduleProvider` module, or
      `{module, opts}` where `opts` are passed to `c:Headways.ScheduleProvider.load/2`.
    * `:refresh`: when `false`, starts the cache without calling the provider,
      for consumer test suites. Defaults to `true`.
  """
  @type option :: {:schedule_provider, ScheduleProvider.t()} | {:refresh, boolean()}

  @typedoc """
  Options for `get/2` and `get_all/3`.

    * `:time`: the time to look up. Defaults to now. The value for the
      effective window containing `:time` is returned.
  """
  @type get_option :: {:time, DateTime.t()}

  @typedoc "Lookup failure reasons. See the module docs."
  @type get_error :: :not_loaded | :unavailable | :no_service | :insufficient_departures

  @type get_result ::
          {:ok, Headways.Range.t()} | {:stale, Headways.Range.t()} | {:error, get_error()}

  @typedoc "Ranges keyed by original route ID."
  @type ranges_by_route :: %{String.t() => Headways.Range.t()}

  @type get_all_result ::
          {:ok, ranges_by_route()} | {:stale, ranges_by_route()} | {:error, get_error()}

  @typedoc """
  Runtime health and cache state.

    * `:load_state`: `:not_loaded` until the first complete dataset is published.
    * `:refreshing?`: whether a refresh is running.
    * `:last_published_at`: time of the last successful publication.
    * `:applied_version` / `:pending_version`: the schedule version in the
      cache, and a newer version detected but not yet published. Either can be
      `:unknown` if the provider does not report versions.
    * `:source_retrieved_at`: the provider's `:retrieved_at` for the applied data.
    * `:consecutive_failures`: failed refreshes since the last success.
    * `:coverage`: effective windows currently in the cache.
  """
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

  @doc "See `Headways.start_link/1`."
  @spec start_link([option()]) :: Agent.on_start()
  def start_link(opts) when is_list(opts) do
    provider = Keyword.fetch!(opts, :schedule_provider)
    validate_provider!(provider)
    refresh = Keyword.get(opts, :refresh, true)

    Agent.start_link(
      fn -> %{schedule_provider: provider, refresh: refresh} end,
      name: __MODULE__
    )
  end

  @doc "See `Headways.get/2`."
  @spec get(Query.t(), [get_option()]) :: get_result()
  def get(query, opts \\ [])

  def get(%{stop_id: stop_id}, opts) when is_binary(stop_id) and is_list(opts),
    do: {:ok, @stub_range}

  def get(%{parent_stop_id: parent_stop_id, direction_id: direction_id, route_ids: [_ | _]}, opts)
      when is_binary(parent_stop_id) and direction_id in [0, 1] and is_list(opts),
      do: {:ok, @stub_range}

  @doc "See `Headways.get_all/3`."
  @spec get_all(String.t(), Headways.Schedule.direction_id(), [get_option()]) :: get_all_result()
  def get_all(parent_stop_id, direction_id, opts \\ [])
      when is_binary(parent_stop_id) and direction_id in [0, 1] and is_list(opts) do
    {:ok, %{"Red" => @stub_range}}
  end

  @doc "See `Headways.status/0`."
  @spec status() :: status()
  def status do
    %{
      load_state: :loaded,
      refreshing?: false,
      last_published_at: nil,
      applied_version: :unknown,
      pending_version: nil,
      source_retrieved_at: nil,
      consecutive_failures: 0,
      coverage: []
    }
  end

  @spec validate_provider!(term()) :: :ok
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
