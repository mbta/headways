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

> The calculation functions are currently stubs; the types and
> documented contracts are stable enough to build consumer adapters against.
```elixir
{:ok, snapshot} = Headways.calculate_day(schedules, ~D[2026-09-30])
# or
{:ok, snapshot} = Headways.calculate_window(schedules, time_window)
```