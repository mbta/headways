# headways
Calculates headway ranges from provided rapid transit schedules.

## Installation

```elixir
def deps do
  [
    {:headways_lib, github: "mbta/headways", tag: "0.1.1"}
  ]
end
```

## Usage

```elixir 
# One Headways.Snapshot per platform / station route set, for every fixed window of the day
{:ok, snapshots} = Headways.calculate_day(schedules, ~D[2026-09-30])

# ...or for a single fixed window (see Headways.time_windows/1)
[_, window | _] = Headways.time_windows(~D[2026-09-30])
{:ok, snapshots} = Headways.calculate_window(schedules, window)

# If you want to segment departures based on your own logic to calculate headways,
# you can pre-parse Schedule data to pass in a Headways.ScheduleGroup. 
{:ok, snapshots} = Headways.calculate_day(pre_grouped_schedules, ~D[2026-09-30])
{:ok, snapshot} = Headways.calculate_window(pre_grouped_schedules, window)

# Store snapshots however you like, e.g. as JSON
json = Headways.Snapshot.encode(snapshots)
{:ok, ^snapshots} = Headways.Snapshot.decode(json)
```

## Choosing how headways are grouped

Which stop fields you set on each `Headways.Schedule` controls which entries are
calculated. This applies to both the pure calculation functions above and the managed runtime.

* **Station headways only:** set `parent_stop_id` and leave `stop_id` as `nil`.
  Each list produces one entry per parent station, merging all of its routes. 
  Nothing is divided by child platform or route.
* **Station and child platform headways:** set both `parent_stop_id` and
  `stop_id`. You get the same merged station entry, plus separate entries for
  each child platform and route.

For example, if you wanted to pass multiple branches of the Green Line within a
single list but only calculate their combined headway, you would format the Schedules like so:

```elixir
%Headways.Schedule{
  trip_id: record.trip_id,
  parent_stop_id: record.parent_station_id,
  route_id: record.route_id,
  direction_id: record.direction_id,
  departure_time: record.timezone_aware_departure_time
}
```

To get a separate station headway for each platform and/or route, include the
 `stop_id` field (or make a separate call for each).

## Managed runtime

Applications that prefer managed refresh scheduling and storage can provide a
module implementing `Headways.ScheduleProvider`:

```elixir
children = [
  {Headways, schedule_provider: MyApp.HeadwaySchedules}
]
```

The provider receives the service dates and fixed windows Headways needs. It
must use that request to retrieve the departures for the relevant service dates,
then return normalized schedules and the coverage it successfully supplied.
Requests usually cover only the current service day. The next one is included
when the 3:00 AM service day boundary is within two refresh intervals. Windows
which have already ended are not requested, so their results drop out of the
cache at the next publication. Return every departure in the requested windows, including those in the
window in progress which have already left:

```elixir
{:ok,
 %{
   schedules: schedules,
   coverage: coverage,
   version: published_version,
   retrieved_at: retrieved_at
 }}
```

The runtime discards the raw schedules after calculation; only calculated
snapshots and source metadata are retained.

`schedules` may also be a list of discrete schedule lists when the application
has already filtered them for separate calculation groups, such as one combined
station group and one per-route group:

```elixir
schedules: [combined_green_schedules, green_d_schedules]
```

### Implementing a provider

A provider owns API access, parsing, filtering, and any bounded transport
retries. It must implement `load/2`:

```elixir
defmodule MyApp.HeadwaySchedules do
  @behaviour Headways.ScheduleProvider

  @impl true
  def load(request, opts) do
    with {:ok, published_data} <-
           MyApp.ScheduleSource.load(request.service_dates, opts),
         {:ok, schedules, coverage} <-
           parse_and_filter(published_data, request.windows) do
      {:ok,
       %{
         schedules: schedules,
         coverage: coverage,
         version: published_data.version,
         retrieved_at: published_data.retrieved_at
       }}
    end
  end

  defp parse_and_filter(published_data, requested_windows) do
    # Convert each consumer record into Headways.Schedule.
    schedules = Enum.map(published_data.records, &to_schedule/1)

    # Report only windows for which the source data is complete. Omitted
    # windows are unavailable, not "no service".
    coverage = Enum.filter(requested_windows, &complete_window?(published_data, &1))

    {:ok, schedules, coverage}
  end

  defp to_schedule(record) do
    %Headways.Schedule{
      trip_id: record.trip_id,
      stop_id: record.child_stop_id,
      parent_stop_id: record.parent_station_id,
      route_id: record.route_id,
      direction_id: record.direction_id,
      departure_time: record.timezone_aware_departure_time
    }
  end

  defp complete_window?(published_data, window) do
    # Your source metadata determines whether this window is complete.
    window in published_data.coverage
  end
end
```

Each calculation group must contain only schedules that should be combined.
Every group must have a single `direction_id`. For combined station headways,
place the matching routes in one group; for separate route output, place those
same routes in separate lists. Headways requests the current and next service
day, including fixed windows before and after midnight. Providers should fetch
on the requested service-date basis and preserve that association when parsing
post-midnight departures.

If a requested window was not fully retrieved, omit it from `coverage`. Return
`{:error, reason}` for a retrieval failure rather than returning an incomplete
dataset as complete. The runtime preserves its active cache on failure.

The runtime starts its initial load in the background, so a provider failure
does not prevent the application from starting. Until the first publication:

```elixir
Headways.get(%{stop_id: "70085"})
#=> {:error, :not_loaded}
```

After publication, use `get/2` for one range or `get_all/3` for a route
breakdown:

```elixir
Headways.get(
  %{parent_stop_id: "place-jfk", direction_id: 0, route_ids: ["Red"]},
  time: requested_time
)

Headways.get_all("place-jfk", 0, time: requested_time)
```

For a parent station, `get` prefers an exact route-set match, then the matching
entry with the fewest additional routes. The returned range includes all routes
in that entry. If multiple smallest matches remain, it returns
`{:error, :ambiguous_routes}`. `get_all` includes only individually calculated
route entries.

Set `refresh: false` in tests to create an empty runtime without provider calls.
`Headways.refresh/0` requests a manual refresh; concurrent requests are
coalesced. `Headways.status/0` reports publication state, refresh health,
schedule versions, retrieval time, failures, and cache coverage.

The runtime emits `[:headways, :refresh, :success]`,
`[:headways, :refresh, :failure]`, and `[:headways, :refresh, :skipped]`
telemetry events.