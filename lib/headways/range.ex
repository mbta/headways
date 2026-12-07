defmodule Headways.Range do
  @moduledoc """
  A rider-facing headway range, readable as "trains every `low` to `high` minutes".

  A range is a two-element tuple of whole minutes: {low, high}

  ## Examples

      # "Trains every 4 to 7 minutes"
      {4, 7}
  """

  @typedoc "Low and high headway, in whole minutes."
  @type t :: {low :: pos_integer(), high :: pos_integer()}
end
