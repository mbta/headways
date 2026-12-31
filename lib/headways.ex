defmodule Headways do
  @moduledoc """
  Calculates rider-facing headway ranges ("trains every `low` to `high` minutes")
  from consumer-supplied schedules that are normalized into `Headways.Schedule` records.

  The result keys (platform/station, direction, routes) are derived from the
  supplied schedules, so callers choose what is calculated by filtering their
  input. For example, pass only `"Green-D"` departures to get D branch
  headways, or all Green Line branches to get a combined headway.
  """

  alias Headways.{
    Calculation,
    Query,
    Runtime,
    Schedule,
    ScheduleGroup,
    Snapshot,
    TimeWindow,
    Validation
  }

  @typedoc "Low and high headway in whole minutes. See `Headways.Range`."
  @type range :: Headways.Range.t()

  @doc """
  Calculates headways for one explicit fixed time window.

  `schedules` is a list of normalized `Headways.Schedule` records for a single
  `direction_id`. Departures outside `time_window` are ignored, so callers may
  pass a full day of schedules. `time_window` must be one of the library's
  fixed windows (see `Headways.TimeWindow`); calculating on demand uses the
  same fixed windows as a full-day calculation, never a rolling window
  starting at request time.

  Alternatively, pass a `Headways.ScheduleGroup` to calculate one caller-defined
  group. Its departures must already be deduplicated; see `Headways.ScheduleGroup`.

  The returned list contains one snapshot per
  child platform, and per parent station / route set, represented in
  `schedules`, or one snapshot for a caller-defined group. Each snapshot
  covers exactly `time_window`.

  ## Errors

  Inputs are validated before calculation with `Headways.Validation`:

    * `{:error, {:invalid_schedule, index, reason}}` - a schedule record is
      malformed (e.g. a `NaiveDateTime` departure time).
    * `{:error, {:mixed_direction_ids, direction_ids}}` - `schedules` contains
      more than one `direction_id`.
    * `{:error, {:invalid_time_window, reason}}` - `time_window` is not a
      valid time window.
    * `{:error, {:invalid_group, {:invalid_field, field}}}` - a group field
      is missing or has the wrong type or value, including an empty list.

  A window with no or too few departures is **not** an error; it produces
  snapshots whose result is `{:error, :no_service}` or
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
      #=> {:ok, [%Headways.Snapshot{stop_id: "70085", result: {:ok, {7, 12}}, ...}]}

      Headways.calculate_window(northbound_and_southbound, window)
      #=> {:error, {:mixed_direction_ids, [0, 1]}}
  """
  @spec calculate_window([Schedule.t()], TimeWindow.t()) ::
          {:ok, [Snapshot.t()]} | {:error, Calculation.calculate_error()}
  @spec calculate_window(ScheduleGroup.t(), TimeWindow.t()) ::
          {:ok, Snapshot.t()} | {:error, Calculation.calculate_error()}
  defdelegate calculate_window(schedules_or_group, time_window), to: Calculation

  @doc """
  Calculates headways for every fixed time window in one service day, using
  either a list of schedules or a caller-defined `Headways.ScheduleGroup`.

  Window boundaries are resolved in `America/New_York`, so a time zone
  database must be configured (see `Headways.Schedule`).

  ## Errors
  See `#Headways.calculate_window/2` documentation for possible errors.
  """
  @spec calculate_day([Schedule.t()] | ScheduleGroup.t(), Date.t()) ::
          {:ok, [Snapshot.t()]}
          | {:error, Validation.schedule_error() | Validation.group_error()}
  defdelegate calculate_day(schedules_or_group, service_day), to: Calculation

  @doc """
  Returns the `Headways.TimeWindow`s for `service_day`, in chronological order.

  These are the windows used by `calculate_day/2`, and the only windows
  accepted by `calculate_window/2`, so consumers can use this to pick a window
  to calculate on demand. Boundaries are resolved in `America/New_York` (see
  `Headways.TimeWindow.local_datetime/2`).
  """
  @spec time_windows(Date.t()) :: [TimeWindow.t()]
  defdelegate time_windows(service_day), to: TimeWindow

  @doc """
  Returns a child spec so the managed runtime can be started in a supervision
  tree with `{Headways, opts}`. See `start_link/1`.
  """
  defdelegate child_spec(opts), to: Runtime

  @doc """
  Starts the optional managed runtime.

  This creates the cache and returns right away. The first schedule load and
  calculation run in the background, and `get/2` returns
  `{:error, :not_loaded}` until they finish. Provider failures never stop the
  application from starting. See `Headways.Runtime` for refresh and staleness
  rules.

  ## Options

    * `:schedule_provider` (required): a module implementing
      `Headways.ScheduleProvider`, or `{module, opts}` to pass
      provider-specific options to `c:Headways.ScheduleProvider.load/2`.
    * `:refresh`: set to `false` in tests to start an empty cache without
      calling the provider. Defaults to `true`.
    * `:refresh_interval`: milliseconds between provider loads.
    * `:refresh_timeout`: maximum provider load duration in milliseconds.
  """
  @spec start_link([Runtime.option()]) :: Supervisor.on_start()
  defdelegate start_link(opts), to: Runtime

  @doc """
  Looks up the headway range for `query` in the managed runtime's cache.

  A parent station query can match an entry containing additional routes;
  see `Headways.Query` for selection and ambiguity rules.

  See `Headways.Runtime` for the full policy.

  The requested time defaults to the current time. Lookups never invoke the
  schedule provider.
  """
  @spec get(Query.t()) :: Runtime.get_result()
  @spec get(Query.t(), [Runtime.get_option()]) :: Runtime.get_result()
  defdelegate get(query, opts \\ []), to: Runtime

  @doc """
  Returns one headway range per route serving `parent_stop_id` in
  `direction_id`, keyed by original route ID. Use this when a touchpoint
  needs a per-route breakdown, like at a shared stop served by multiple routes.
  Only individually calculated route entries are included.

  See `Headways.Runtime` for the full policy.

  """
  @spec get_all(String.t(), Schedule.direction_id()) :: Runtime.get_all_result()
  @spec get_all(String.t(), Schedule.direction_id(), [Runtime.get_option()]) ::
          Runtime.get_all_result()
  defdelegate get_all(parent_stop_id, direction_id, opts \\ []), to: Runtime

  @doc """
  Reports the managed runtime's load state, refresh health, schedule versions
  and cache coverage. See `t:Headways.Runtime.status/0` for each field.

  Consumers own logging and alerting, for example for failed first loads,
  repeated failures, or coverage running out.

  """
  @spec status() :: Runtime.status()
  defdelegate status(), to: Runtime

  @doc """
  Requests an immediate schedule refresh.

  Only one provider call runs at a time. Refresh requests made while a refresh
  is running are coalesced into at most one follow-up refresh.
  """
  @spec refresh() :: :ok
  defdelegate refresh(), to: Runtime
end
