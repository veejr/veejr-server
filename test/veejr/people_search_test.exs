defmodule Veejr.PeopleSearchTest do
  use Veejr.DataCase, async: false

  import Veejr.AccountsFixtures

  alias Veejr.{Accounts, RateLimiter, Repo, Social}
  alias Veejr.Accounts.User

  setup do
    searcher = user_fixture(%{username: "searcher"})
    %{searcher: searcher}
  end

  defp names({:ok, results}), do: Enum.map(results, & &1.user.username)

  test "matches the start of a username or of any word in a display name", %{searcher: me} do
    user_fixture(%{username: "alice_w", display_name: "Wonder Land"})
    user_fixture(%{username: "bob", display_name: "Alice Smith"})
    user_fixture(%{username: "carol", display_name: "Mary Alicea"})
    user_fixture(%{username: "dave", display_name: "Malice"})

    # "Malice" has "ali" inside a word, not at its start.
    assert names(Social.search_people(me, "Ali")) == ["alice_w", "bob", "carol"]
    assert names(Social.search_people(me, "alicea")) == ["carol"]
    assert names(Social.search_people(me, "@alice_w")) == ["alice_w"]
  end

  test "ranks an exact username first, then username matches", %{searcher: me} do
    user_fixture(%{username: "annabel", display_name: "Ann Zed"})
    user_fixture(%{username: "zed", display_name: "Ann Other"})
    user_fixture(%{username: "ann", display_name: "Zzz"})

    assert names(Social.search_people(me, "ann")) == ["ann", "annabel", "zed"]
  end

  test "short queries find no one", %{searcher: me} do
    user_fixture(%{username: "al_short"})
    assert Social.search_people(me, "al") == {:ok, []}
    assert Social.search_people(me, "  @a ") == {:ok, []}
  end

  test "LIKE wildcards in the query are literal", %{searcher: me} do
    user_fixture(%{username: "under_score"})
    user_fixture(%{username: "underxscore"})

    assert names(Social.search_people(me, "under_")) == ["under_score"]
    assert Social.search_people(me, "%%%") == {:ok, []}
  end

  test "leaves out the searcher, hidden, suspended and remote accounts", %{searcher: me} do
    visible = user_fixture(%{username: "findme_visible"})
    hidden = user_fixture(%{username: "findme_hidden"})
    {:ok, _} = Accounts.set_discoverable(hidden, false)

    suspended = user_fixture(%{username: "findme_suspended"})
    suspended |> Ecto.Changeset.change(suspended_at: DateTime.utc_now(:second)) |> Repo.update!()

    %User{}
    |> Ecto.Changeset.change(
      email: "remote+findme@remote.example.invalid",
      username: "findme_remote",
      host: "remote.example"
    )
    |> Repo.insert!()

    assert names(Social.search_people(me, "findme")) == [visible.username]
    assert names(Social.search_people(me, "searcher")) == []

    # Hidden from search is not unreachable: the exact username still works.
    assert {:ok, _request} = Social.send_friend_request(me, hidden.username)
  end

  test "reports how each person relates to the searcher", %{searcher: me} do
    friend = user_fixture(%{username: "rel_friend"})
    asked = user_fixture(%{username: "rel_asked"})
    asker = user_fixture(%{username: "rel_asker"})
    user_fixture(%{username: "rel_stranger"})

    {:ok, request} = Social.send_friend_request(me, friend.username)
    {:ok, _} = Social.accept_friend_request(friend, request.id)
    {:ok, _} = Social.send_friend_request(me, asked.username)
    {:ok, _} = Social.send_friend_request(asker, me.username)

    {:ok, results} = Social.search_people(me, "rel_")

    assert Map.new(results, &{&1.user.username, &1.relationship}) == %{
             "rel_friend" => :friends,
             "rel_asked" => :requested,
             "rel_asker" => :incoming,
             "rel_stranger" => :none
           }
  end

  test "returns at most 20 people", %{searcher: me} do
    for i <- 1..25, do: user_fixture(%{username: "many_#{i}"})
    assert {:ok, results} = Social.search_people(me, "many")
    assert length(results) == 20
  end

  describe "budget" do
    setup do
      previous = Application.get_env(:veejr, :rate_limits)

      Application.put_env(
        :veejr,
        :rate_limits,
        Keyword.put(previous, :people_search, {2, :timer.minutes(1)})
      )

      RateLimiter.reset()

      on_exit(fn ->
        Application.put_env(:veejr, :rate_limits, previous)
        RateLimiter.reset()
      end)
    end

    test "each account has a per-minute search budget", %{searcher: me} do
      other = user_fixture(%{username: "other_searcher"})

      assert {:ok, _} = Social.search_people(me, "anyone")
      assert {:ok, _} = Social.search_people(me, "anyone")
      assert {:error, {:rate_limited, seconds}} = Social.search_people(me, "anyone")
      assert seconds > 0

      # Too-short queries cost nothing, and budgets are per account.
      assert {:ok, []} = Social.search_people(me, "an")
      assert {:ok, _} = Social.search_people(other, "anyone")
    end
  end
end
