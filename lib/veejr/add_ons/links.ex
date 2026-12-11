defmodule Veejr.AddOns.Links do
  @moduledoc """
  A member's pinned links, shown as a grid of icons.

  The browser seals each link's address, label, and optional emoji to the
  owner's key, so the server never learns which sites a member keeps. Icons are
  resolved in the browser from the linked site itself. Storage is shared with
  the diary; see `Veejr.AddOns.SealedEntries`.
  """

  alias Veejr.AddOns.SealedEntries

  @kind "self_link"
  # Generous for a home screen, small enough to load in one reply.
  @max_links 300
  @max_bytes 8_000

  def max_links, do: @max_links

  def list(scope), do: SealedEntries.list(scope, @kind, @max_links)

  def save(scope, params) do
    if is_nil(params["id"]) and SealedEntries.count(scope, @kind) >= @max_links do
      {:error, :full}
    else
      SealedEntries.save(scope, @kind, "link", @max_bytes, params)
    end
  end

  def delete(scope, id), do: SealedEntries.delete(scope, @kind, id)
end
