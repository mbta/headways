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
# One Headways.Snapshot per platform / station route set, for every effective window of the day
{:ok, snapshots} = Headways.calculate_day(schedules, ~D[2026-09-30])

# ...or for a single effective window (see Headways.effective_windows/1)
[_, window | _] = Headways.effective_windows(~D[2026-09-30])
{:ok, snapshots} = Headways.calculate_window(schedules, window)

# Store snapshots however you like, e.g. as JSON
json = Headways.Snapshot.encode(snapshots)
{:ok, ^snapshots} = Headways.Snapshot.decode(json)
```
