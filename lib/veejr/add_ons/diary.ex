defmodule Veejr.AddOns.Diary do
  @moduledoc "Owner-scoped encrypted journal entries; see `Veejr.AddOns.SealedEntries`."

  alias Veejr.AddOns.SealedEntries

  @kind "self_diary"
  @page_size 20
  @max_bytes 96_000

  def page(scope, cursor), do: SealedEntries.page(scope, @kind, cursor, @page_size)

  def save(scope, params), do: SealedEntries.save(scope, @kind, "diary", @max_bytes, params)

  def delete(scope, id), do: SealedEntries.delete(scope, @kind, id)
end
