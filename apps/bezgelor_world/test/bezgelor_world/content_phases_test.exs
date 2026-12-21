defmodule BezgelorWorld.ContentPhasesTest do
  @moduledoc """
  Content phases (Reckless fork): the manifest compiles, gates close and open with the phase,
  caps and Prime limits follow the closed gates, vendors are filtered and charged, and boss
  tables replace random gear only while phases are on.
  """
  use ExUnit.Case, async: false
  @moduletag :no_client_data

  alias BezgelorWorld.ContentPhases
  alias BezgelorWorld.ContentPhases.{Commands, Loot, Manifest, Vendors}

  @manifest %{
    "current_phase" => 1,
    "phases" => [%{"id" => 1, "name" => "Pre-Raid"}, %{"id" => 2, "name" => "GA"}, %{"id" => 3, "name" => "DS"}],
    "gates" => [
      %{
        "id" => "raid",
        "unlock_phase" => 2,
        "worlds" => [1462],
        "portal_creatures" => [59199],
        "items" => [500],
        "vendor_creatures" => [70002],
        "matching_maps" => [77],
        "world_bosses" => ["metal-maw-prime"]
      },
      %{"id" => "also_500", "unlock_phase" => 3, "items" => [500]},
      %{"id" => "prime", "unlock_phase" => 3, "prime_max_level" => 0, "account_currencies" => [15]},
      %{"id" => "catchup", "unlock_phase" => 3, "vendor_item_level_caps" => %{"default" => 80, "70000" => 0}},
      %{
        "id" => "materials",
        "unlock_phase" => 1,
        "vendor_additions" => %{
          "36428" => [%{"item_id" => 600, "costs" => [%{"type" => 2, "item_or_currency_id" => 4, "quantity" => 1500}]}]
        }
      }
    ],
    "loot_item_level_caps" => %{
      "1" => %{"open_world" => 60, "dungeon" => %{"normal" => 70, "veteran" => 80}, "world_boss" => 80},
      "3" => %{"dungeon" => %{"normal" => 90, "veteran" => 100}}
    }
  }

  setup do
    {:ok, m} = Manifest.compile(@manifest)
    on_exit(fn -> ContentPhases.reset() end)
    %{m: m}
  end

  describe "the shipped manifest" do
    test "compiles, with unique gates and the Phase 1 caps" do
      assert {:ok, m} = Manifest.load(Path.join(Manifest.priv_dir(), "manifest.json"))
      assert length(m.gates) > 10
      assert %{dungeon: %{normal: 70, veteran: 80}, world_boss: %{normal: 80}} = m.loot_caps[1]
      assert Enum.any?(m.gates, &(&1.id == "legendary.eldan_gauntlets" and &1.unlock_phase == 1))
    end

    test "the vendor extra costs load: imprints cost an item and Glory, raid gear an imprint" do
      costs = Vendors.extra_costs()
      assert [%{type: 1, quantity: 1}, %{type: 2, item_or_currency_id: 7}] = costs[70002][60418]
      assert [%{type: 1, item_or_currency_id: 60401, quantity: 1}] = costs[70002][69808]
      assert map_size(costs[70004]) == 180
    end
  end

  describe "gates" do
    test "closed below their phase, open at it, and an id held while any gate naming it is closed", %{m: m} do
      ContentPhases.put_phase(1, m)
      refute ContentPhases.world_open?(1462)
      refute ContentPhases.portal_open?(59199)
      refute ContentPhases.world_boss_open?("metal-maw-prime")
      assert ContentPhases.world_open?(22)

      ContentPhases.put_phase(2, m)
      assert ContentPhases.world_open?(1462)
      refute ContentPhases.item_open?(500)

      ContentPhases.put_phase(3, m)
      assert ContentPhases.item_open?(500)
    end

    test "phase off opens everything", %{m: m} do
      ContentPhases.put_phase(:all, m)
      assert ContentPhases.world_open?(1462)
      assert ContentPhases.item_open?(500)
      assert ContentPhases.loot_cap(:dungeon, true) == nil
    end

    test "why names each gate", %{m: m} do
      ContentPhases.put_phase(2, m)
      assert Enum.sort(ContentPhases.why(:items, 500)) == [{"also_500", 3, false}, {"raid", 2, true}]
    end
  end

  describe "limits" do
    test "Prime is capped while its gate is closed", %{m: m} do
      ContentPhases.put_phase(1, m)
      assert ContentPhases.prime_max(15) == 0
      ContentPhases.put_phase(3, m)
      assert ContentPhases.prime_max(15) == 15
    end

    test "loot caps by context and difficulty, the latest table at or below the phase", %{m: m} do
      ContentPhases.put_phase(1, m)
      assert ContentPhases.loot_cap(:dungeon, false) == 70
      assert ContentPhases.loot_cap(:dungeon, true) == 80
      assert ContentPhases.loot_cap(:open_world, false) == 60
      assert ContentPhases.loot_cap(:raid, false) == nil

      ContentPhases.put_phase(2, m)
      assert ContentPhases.loot_cap(:dungeon, true) == 80

      ContentPhases.put_phase(3, m)
      assert ContentPhases.loot_cap(:dungeon, true) == 100
      assert ContentPhases.loot_cap(:open_world, false) == nil
    end

    test "capped gear candidates drop items above the cap and gated items", %{m: m} do
      ContentPhases.put_phase(1, m)
      usable = Loot.capped(& &1, Loot.context(%{}, :dungeon, true))
      items = [%{id: 1, pl: 78}, %{id: 2, pl: 90}, %{id: 500, pl: 50}]
      assert usable.(items) == [%{id: 1, pl: 78}]
    end

    test "the group finder hides maps of closed gates", %{m: m} do
      ContentPhases.put_phase(1, m)
      maps = [%{id: 77, game_type_id: 1, world_id: 900}, %{id: 78, game_type_id: 1, world_id: 1462}, %{id: 79, game_type_id: 1, world_id: 900}]
      assert ContentPhases.filter_maps(maps) == [%{id: 79, game_type_id: 1, world_id: 900}]
    end

    test "vendor caps and additions", %{m: m} do
      ContentPhases.put_phase(1, m)
      assert ContentPhases.vendor_item_level_cap(70000) == 0
      assert ContentPhases.vendor_item_level_cap(12345) == 80
      assert [%{item_id: 600, costs: [%{type: 2, quantity: 1500}]}] = ContentPhases.vendor_additions(36428)
      refute ContentPhases.vendor_open?(70002)
      refute ContentPhases.account_currency_open?(15)
    end
  end

  describe "vendors" do
    test "a closed vendor opens empty", %{m: m} do
      ContentPhases.put_phase(1, m)
      shop = Vendors.apply(70002, %{categories: [], items: [%{index: 1, item_id: 69808, category_index: 0}]})
      assert shop.items == []
    end

    test "an open vendor charges its retail extra costs", %{m: m} do
      ContentPhases.put_phase(3, m)
      shop = Vendors.apply(70002, %{categories: [], items: [%{index: 1, item_id: 69808, category_index: 0}]})
      assert [%{index: 1, extra_cost1: %{type: 1, item_or_currency_id: 60401}}] = shop.items
    end
  end

  describe "boss tables" do
    test "are not used with phases off" do
      ContentPhases.put_phase(:all)
      drops = [%{kind: :item, item_id: 9, count: 1, quality: 4, source: :gear}]
      assert Loot.boss_drops(drops, %{creature_id: 33406}, %{}, fn -> 0.0 end) == drops
    end
  end

  describe "/c phase" do
    test "shows the phase and the closed gates", %{m: m} do
      ContentPhases.put_phase(1, m)
      text = Commands.run([], nil)
      assert text =~ "Content phase 1 (Pre-Raid)"
      assert text =~ "raid (2)"
      assert Commands.run(["why", "world", "1462"], nil) =~ "raid (phase 2, closed)"
      assert Commands.run(["why", "item", "x"], nil) =~ "Not an id"
    end
  end
end
