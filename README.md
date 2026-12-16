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