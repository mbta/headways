defmodule Headways.ScheduleProvider do
  @moduledoc """
  Behaviour for the consumer-owned schedule provider used by the managed runtime
  (`Headways.start_link/1`).

  The provider decides which routes and platforms to fetch. Headways calculates
  and caches results only for the coverage the provider returns. Consumers do
  not pass route or platform IDs to Headways.

  Pure calculation API consumers (`Headways.calculate_day/2`, `Headways.calculate_window/2`)
  do not need a schedule provider.
  """

  alias Headways.{Schedule, TimeWindow}

  @typedoc "A fixed time window the runtime needs covered. See `Headways.TimeWindow`."
  @type window :: TimeWindow.t()

  @typedoc """
  Data the runtime needs. `service_dates` are the service days to cover
  and `windows` are the fixed time windows within them to cover. Windows which
  have already ended are left out. Return all departures in the requested
  windows, including those in the window in progress which have already left.
  """
  @type request :: %{service_dates: [Date.t()], windows: [window()]}

  @typedoc """
  Schedule data returned by a provider.

    * `:schedules` (required): either one list of normalized departures or a
      list of discrete schedule lists. Each supplied list is already filtered
      and is calculated independently by the runtime. This lets a provider
      request combined route headways and per-route headways in the same load.
    * `:coverage`: the fixed time windows the provider has fully covered.
      Defaults to the requested `windows`. Windows left out are treated as
      missing coverage, not as having no service.
    * `:version`: the published schedule version in the data, or `:unknown`.
    * `:retrieved_at`: the time at which this dataset was retrieved, or `nil`
      when unknown.
  """
  @type schedule_data :: %{
          required(:schedules) => [Schedule.t()] | [[Schedule.t()]],
          optional(:coverage) => [window()],
          optional(:version) => String.t() | :unknown,
          optional(:retrieved_at) => DateTime.t()
        }

  @typedoc "A provider module, with optional provider-specific options passed to `c:load/2`."
  @type t :: module() | {module(), keyword()}

  @doc "Loads schedules for `request`."
  @callback load(request :: request(), opts :: keyword()) ::
              {:ok, schedule_data :: schedule_data()} | {:error, reason :: term()}
end
