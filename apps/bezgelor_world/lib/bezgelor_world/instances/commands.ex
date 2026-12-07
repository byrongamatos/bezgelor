defmodule BezgelorWorld.Instances.Commands do
  @moduledoc """
  GM chat commands for instanced maps (F4), `/c instance ...`:

    * `/c instance enter <worldId> [normal|veteran] [prime]` - into your group's
      (or your own) instance of a world, at its entrance
    * `/c instance join <worldId> <instanceId>` - into a given running instance
    * `/c instance leave` - out to your return location
    * `/c instance reset [all|<worldId>]` - reset your (as leader, your group's)
      instances nobody is in (as `/resetinstances`)
    * `/c instance kill` - reset the instance you are in by force: everyone goes
      to their return location (GM reset)
    * `/c instance list` - running instances
    * `/c instance info` - the instance you are in, your lockouts

  Run in the player's connection; return `{packets, state}`.
  """

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.Chat.ServerChat
  alias BezgelorWorld.Instances
  alias BezgelorWorld.Instances.Rules

  require Logger

  @usage "Usage: /c instance enter <worldId> [normal|veteran] [prime] | join <worldId> <instanceId> | leave | " <>
           "reset [all|<worldId>] | kill | list | info"

  @doc "Run `/c instance <args>`."
  @spec run([String.t()], map()) :: {list(), map()}
  def run(["enter", world | rest], state) do
    with {world_id, ""} <- Integer.parse(world),
         true <- Rules.instanced?(world_id) || {:error, "World #{world_id} is not an instanced world."} do
      opts = %{
        difficulty: if("veteran" in rest, do: 1, else: 0),
        prime_level: Enum.find_value(rest, 0, &int/1),
        bypass_limit: true
      }

      log(state, "enter #{world_id} #{inspect(opts)}")
      entered(Instances.teleport_in(state, world_id, opts), world_id)
    else
      {:error, text} -> reply(state, text)
      _ -> reply(state, @usage)
    end
  end

  def run(["join", world, instance], state) do
    with {world_id, ""} <- Integer.parse(world),
         {instance_id, ""} <- Integer.parse(instance) do
      log(state, "join #{world_id}/#{instance_id}")
      entered(Instances.teleport_in(state, world_id, %{instance_id: instance_id}), world_id)
    else
      _ -> reply(state, @usage)
    end
  end

  def run(["leave"], state) do
    case Instances.exit_instance(state, :gm) do
      {:ok, packets, state} -> {packets, state}
      {{:error, :not_in_instance}, packets, state} -> {packets ++ system("You are not in an instance."), state}
      {{:error, reason}, packets, state} -> {packets ++ system("Can't leave: #{reason}"), state}
    end
  end

  def run(["reset"], state), do: run(["reset", "all"], state)

  def run(["reset", scope], state) do
    # The reset's own reply (ServerInstanceResetResult/Failed) is for the
    # instance settings dialog and isn't sent: the stock addon errors on it
    # when the dialog hasn't been opened. The GM gets a chat line instead.
    _packets =
      case scope do
        "all" ->
          Instances.reset(state, :all)

        world ->
          case Integer.parse(world) do
            {world_id, ""} ->
              state = put_in(state.session_data[:instance_portal], %{unit_id: 0, world_id: world_id})
              Instances.reset(state, {:portal, 0})

            _ ->
              []
          end
      end

    {system("Instance reset requested (#{scope})."), state}
  end

  def run(["kill"], state) do
    case state.session_data[:zone_key] do
      {_world_id, instance_id} = key when instance_id != 1 ->
        log(state, "kill #{inspect(key)}")

        case Instances.force_reset(key) do
          :ok -> reply(state, "Instance #{inspect(key)} reset; everyone inside is sent out.")
          {:error, reason} -> reply(state, "Can't reset #{inspect(key)}: #{reason}")
        end

      _ ->
        reply(state, "You are not in an instance.")
    end
  end

  def run(["list"], state) do
    lines =
      for i <- Instances.list() do
        "#{i.world_id}/#{i.instance_id} #{i.kind} #{inspect(i.owner)} diff #{i.difficulty} " <>
          "players #{map_size(i.occupants)} defeated #{Enum.join(i.defeated, ",")}"
      end

    reply(state, if(lines == [], do: "No instances running.", else: Enum.join(lines, "\n")))
  end

  def run(["info"], state) do
    session = state.session_data

    here =
      case session[:zone_key] do
        {w, i} when i != 1 -> "In instance #{w}/#{i} (#{Rules.kind(w)})."
        {w, _} -> "In the open world #{w}."
        _ -> "Not in the world."
      end

    lockouts =
      case session[:character_id] && BezgelorDb.Instances.lockouts(session[:character_id]) do
        [_ | _] = list ->
          Enum.map_join(list, "; ", &"world #{&1.world_id} instance #{&1.instance_id} until #{&1.expires_at} (#{Enum.join(&1.encounters, ",")})")

        _ ->
          "no lockouts"
      end

    reply(state, "#{here} Lockouts: #{lockouts}")
  end

  def run(_args, state), do: reply(state, @usage)

  defp entered({packets, state}, world_id) do
    if state.session_data[:pending_teleport],
      do: {packets, state},
      else: {packets ++ system("Could not enter world #{world_id}."), state}
  end

  defp int(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp log(state, what),
    do: Logger.info("[Instance] GM #{state.session_data[:character_name]}: /c instance #{what}")

  defp reply(state, text), do: {system(text), state}
  defp system(text), do: [{:server_chat, encode(ServerChat.system(text))}]

  defp encode(%module{} = packet) do
    {:ok, writer} = module.write(packet, PacketWriter.new())
    PacketWriter.to_binary(writer)
  end
end
