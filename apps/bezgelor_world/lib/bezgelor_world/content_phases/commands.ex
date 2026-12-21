defmodule BezgelorWorld.ContentPhases.Commands do
  @moduledoc """
  The `/c phase` GM commands (Reckless fork):

    * `/c phase` - the current phase and the closed gates
    * `/c phase gates` - every gate, open or closed, with its unlock phase
    * `/c phase why <kind> <id>` - the gates that name a world, portal, quest, item, vendor,
      schematic, track, row, boss, currency, map or gametype, and whether each is open
    * `/c phase set <n>` - set the realm's phase (kept across restarts); `set off` opens every gate
    * `/c phase reload` - read the manifest and the stored phase again

  Each returns the reply text. A change is logged `[ContentPhases]` with the account.
  """

  alias BezgelorWorld.ContentPhases

  @usage "Usage: /c phase [gates | why <kind> <id> | set <n|off> | reload]"

  @kinds %{
    "world" => :worlds,
    "portal" => :portal_creatures,
    "ship" => :transport_creatures,
    "quest" => :quests,
    "item" => :items,
    "vendor" => :vendor_creatures,
    "schematic" => :schematics,
    "track" => :reward_tracks,
    "row" => :reward_track_rows,
    "boss" => :world_bosses,
    "currency" => :account_currencies,
    "map" => :matching_maps,
    "gametype" => :matching_game_types
  }

  @doc "Run a `/c phase` command for `account_id`."
  @spec run([String.t()], integer() | nil) :: String.t()
  def run(args, account_id)

  def run([], _account_id) do
    closed = ContentPhases.closed_gates()

    "Content phase #{label(ContentPhases.current())}. " <>
      if closed == [],
        do: "Every gate is open.",
        else: "Closed: " <> Enum.map_join(closed, ", ", &"#{&1.id} (#{&1.unlock_phase})")
  end

  def run(["gates"], _account_id) do
    ContentPhases.manifest().gates
    |> Enum.map_join("; ", fn g ->
      "#{g.id}: phase #{g.unlock_phase}, #{if ContentPhases.open_phase?(g.unlock_phase), do: "open", else: "closed"}"
    end)
    |> case do
      "" -> "No gates (the manifest did not load?)."
      text -> text
    end
  end

  def run(["why", kind, id], _account_id) when is_map_key(@kinds, kind) do
    key = if kind == "boss", do: id, else: parse(id)

    case key && ContentPhases.why(@kinds[kind], key) do
      nil ->
        "Not an id: #{id}"

      [] ->
        "No gate names #{kind} #{id}: it is not held back."

      gates ->
        "#{kind} #{id}: " <>
          Enum.map_join(gates, ", ", fn {g, unlock, open?} ->
            "#{g} (phase #{unlock}, #{if open?, do: "open", else: "closed"})"
          end)
    end
  end

  def run(["why" | _], _account_id), do: "Usage: /c phase why <#{@kinds |> Map.keys() |> Enum.sort() |> Enum.join("|")}> <id>"

  def run(["set", value], account_id) do
    phase = if value in ["off", "all"], do: 0, else: parse(value)

    case phase && ContentPhases.set(phase, account_id) do
      nil -> @usage
      {:ok, p} -> "Content phase is now #{label(p)}. " <> run([], account_id)
      {:error, reason} -> "Could not set the phase: #{inspect(reason)}"
    end
  end

  def run(["reload"], _account_id) do
    BezgelorWorld.ContentPhases.Loot.reload_tables()
    :persistent_term.erase({BezgelorWorld.ContentPhases.Vendors, :extra_costs})

    case ContentPhases.reload() do
      {:ok, p} -> "Reloaded the content phase manifest: phase #{label(p)}, #{length(ContentPhases.manifest().gates)} gates."
      {:error, reason} -> "The manifest did not load (#{inspect(reason)}); the old one stays in use."
    end
  end

  def run(_args, _account_id), do: @usage

  defp label(:all), do: "off (every gate open)"

  defp label(n) do
    case List.keyfind(ContentPhases.manifest().phases, n, 0) do
      {_, name} -> "#{n} (#{name})"
      nil -> "#{n}"
    end
  end

  defp parse(s) do
    case Integer.parse(s) do
      {n, ""} when n >= 0 -> n
      _ -> nil
    end
  end
end
