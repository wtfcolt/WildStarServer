defmodule BezgelorWorld.ContentPhasesDataTest do
  @moduledoc """
  Content phases on the client data (Reckless fork): the shipped manifest at Phase 1 closes the
  raid vendors, hides the catch-up gear, charges the retail imprint costs once open, offers the
  Master crafting materials, and keeps random gear under each context's cap.
  """
  use ExUnit.Case, async: false

  alias BezgelorWorld.ContentPhases
  alias BezgelorWorld.ContentPhases.Loot, as: PhaseLoot
  alias BezgelorWorld.Loot.{Config, Profile, Roller}
  alias BezgelorWorld.Vendor

  @joka 70002
  @horato 70000
  @gigax 55030
  @redfire 36428

  setup do
    on_exit(fn -> ContentPhases.reset() end)
    :ok
  end

  defp shop(creature_id) do
    {:ok, packet} = Vendor.open(creature_id, 1)
    packet.items
  end

  defp level(id), do: BezgelorData.get_item(id) |> elem(1) |> Map.get(:power_level)
  defp gear?(id), do: (BezgelorData.get_item(id) |> elem(1) |> Map.get(:family_id)) in [1, 2, 15]

  test "Phase 1 vendors: raid vendors closed, catch-up gear hidden, other stock kept" do
    ContentPhases.put_phase(1)
    assert shop(@joka) == []

    horato = shop(@horato)
    refute Enum.any?(horato, &gear?(&1.item_id))

    gigax = shop(@gigax)
    assert gigax != []
    assert gigax |> Enum.filter(&gear?(&1.item_id)) |> Enum.all?(&(level(&1.item_id) <= 78))

    ContentPhases.put_phase(:all)
    assert Enum.any?(shop(@horato), &gear?(&1.item_id))
    assert Enum.any?(shop(@gigax), &(gear?(&1.item_id) and level(&1.item_id) == 80))
  end

  test "an open Joka charges imprints for raid gear, and old raid gear plus Glory for imprints" do
    ContentPhases.put_phase(:all)
    items = Map.new(shop(@joka), &{&1.item_id, &1})
    assert %{extra_cost1: %{type: 1, item_or_currency_id: 60401, quantity: 1}} = items[69808]
    assert %{extra_cost1: %{type: 1}, extra_cost2: %{type: 2, item_or_currency_id: 7}} = items[60418]
  end

  test "Phase 1 tradeskill vendors sell the Complexity Transducer and Matrix for vouchers" do
    ContentPhases.put_phase(1)
    items = Map.new(shop(@redfire), &{&1.item_id, &1})
    assert Map.has_key?(items, 85143)
    assert %{extra_cost1: %{type: 2, item_or_currency_id: 4, quantity: 1500}} = items[81886]
    refute Map.has_key?(items, 85144)
    assert Vendor.buy_price(85143) == [{4, 300}, {0, 0}]
  end

  test "veteran Stormtalon drops from its own table, one for one, and a Complexity Matrix on a lucky roll" do
    ContentPhases.put_phase(1)
    table = PhaseLoot.tables()[33406]
    gear = for id <- [1, 2], do: %{kind: :item, item_id: id, count: 1, quality: 4, source: :gear}
    cash = %{kind: :cash, item_id: 1, count: 10, quality: 0, source: :credits}

    drops = PhaseLoot.boss_drops([cash | gear], %Profile{creature_id: 33406}, %{}, fn -> 0.0 end)
    picks = for %{source: :gear, item_id: id} <- drops, do: id
    assert length(picks) == 2 and Enum.uniq(picks) == picks
    assert Enum.all?(picks, &(&1 in table.gear))
    assert Enum.any?(drops, &(&1.item_id == 81886))
    assert cash in drops

    drops = PhaseLoot.boss_drops(gear, %Profile{creature_id: 33406}, %{}, fn -> 0.99 end)
    refute Enum.any?(drops, &(&1.item_id == 81886))
  end

  test "every boss table item is a current, non-retired item of ilvl 80 or less, quality 5 or less" do
    for {_creature, t} <- PhaseLoot.tables(), id <- t.gear do
      {:ok, item} = BezgelorData.get_item(id)
      assert item.power_level <= 80 and item.quality_id <= 5 and Bitwise.band(item.flags || 0, 0x4000) == 0, "#{id}"
    end
  end

  test "a world boss without a table drops no legendaries" do
    ContentPhases.put_phase(1)
    config = PhaseLoot.context(Config.get(), :world_boss)
    legendary = %{kind: :item, item_id: 1, count: 1, quality: 6, source: :gear}
    drops = PhaseLoot.boss_drops([legendary], %Profile{creature_id: 30921, level: 50}, config, &:rand.uniform/0)
    assert Enum.all?(drops, &(&1.quality <= 5))
  end

  test "random gear stays under each context's Phase 1 cap" do
    ContentPhases.put_phase(1)
    config = Config.get()
    profile = %Profile{level: 50}
    rand = &:rand.uniform/0

    for {context, veteran?, cap} <- [{:open_world, false, 60}, {:dungeon, true, 80}, {:dungeon, false, 70}, {:world_boss, false, 80}],
        quality <- [3, 4, 5],
        _ <- 1..60 do
      case Roller.gear_item(profile, quality, PhaseLoot.context(config, context, veteran?), [], rand) do
        nil -> :ok
        item -> assert item.pl <= cap, "#{context} #{veteran?}: #{item.id} at #{item.pl}"
      end
    end
  end

  test "a veteran expedition's own item, above the Phase 1 cap, waits for a phase without it" do
    alias BezgelorWorld.PublicEvent.Rewards
    worlds = for %{"kind" => "expedition"} = doc <- BezgelorData.Instances.all(), do: doc["world_id"]
    items = fn -> Enum.flat_map(worlds, &Rewards.expedition_item(:expedition, 3, &1, %{difficulty: 1}, 1, fn -> 0.0 end)) end

    ContentPhases.put_phase(:all)
    assert items.() != []
    ContentPhases.put_phase(1)
    assert items.() == []
  end
end
