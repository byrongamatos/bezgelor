defmodule BezgelorWorld.Handler.DyeItemReasonTest do
  @moduledoc """
  ClientItemGenericUnlock (right-click a dye in the bags): `AccountHandler.use_dye_item/2`
  unlocks the dye for the account and uses the item up. The item update went out with
  the reason `:consumed`, which `NetworkItem` has no value for, so writing the
  ServerItemDelete (or ServerItemStackCountUpdate) raised a FunctionClauseError and
  closed the player's world connection after the dye was already used up.

  The reason is now `:generic_unlock`, ItemUpdateReason GenericUnlock 0x2F (the client's
  Item.CodeEnumItemUpdateReason.GenericUnlock).

  Item 29004 is Spirovine Dye (GenericUnlockSet 101).
  """
  use BezgelorDb.DataCase

  import Bitwise

  alias BezgelorDb.{Accounts, Characters, Realms, Repo}
  alias BezgelorDb.Schema.InventoryItem
  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.{ServerItemDelete, ServerItemStackCountUpdate}
  alias BezgelorWorld.Handler.AccountHandler

  @dye 29004
  @generic_unlock 0x2F

  setup do
    {:ok, account} =
      Accounts.create_account("dye#{System.unique_integer([:positive])}@test.com", "password123")

    realm =
      List.first(Realms.list_realms()) ||
        elem(
          Realms.create_realm(%{name: "DyeRealm", address: "127.0.0.1", port: 24000, type: :pve}),
          1
        )

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: "Dyer#{System.unique_integer([:positive])}",
        sex: 0,
        race: 1,
        class: 1,
        faction_id: 167,
        world_id: 426,
        world_zone_id: 1
      })

    {:ok, ctx: %{character_id: character.id, account_id: account.id}, character: character}
  end

  defp put_dye(character, quantity) do
    %InventoryItem{}
    |> InventoryItem.changeset(%{
      character_id: character.id,
      item_id: @dye,
      container_type: :bag,
      bag_index: 0,
      slot: 0,
      quantity: quantity,
      max_stack: 20
    })
    |> Repo.insert!()
  end

  # What InventoryHandler.reply/2 does with each packet before it goes to the client.
  defp encode!(packets) do
    Enum.map(packets, fn packet ->
      {:ok, writer} = packet.__struct__.write(packet, PacketWriter.new())
      {packet, PacketWriter.to_binary(writer)}
    end)
  end

  test "using the last dye writes its ServerItemDelete with reason GenericUnlock", %{ctx: ctx, character: c} do
    item = put_dye(c, 1)

    {packets, [:items_changed]} = AccountHandler.use_dye_item(ctx, %{location: 1, bag_index: 0})

    assert [{%ServerItemDelete{guid: guid, reason: :generic_unlock}, binary}] =
             encode!(packets) |> Enum.filter(&match?({%ServerItemDelete{}, _}, &1))

    assert guid == item.id
    <<_guid::little-64, reason_bits::8>> = binary
    assert (reason_bits &&& 0x3F) == @generic_unlock
    refute Repo.get(InventoryItem, item.id)
  end

  test "using one dye from a stack writes its ServerItemStackCountUpdate", %{ctx: ctx, character: c} do
    item = put_dye(c, 2)

    {packets, [:items_changed]} = AccountHandler.use_dye_item(ctx, %{location: 1, bag_index: 0})

    assert [{%ServerItemStackCountUpdate{stack_count: 1, reason: :generic_unlock}, _binary}] =
             encode!(packets) |> Enum.filter(&match?({%ServerItemStackCountUpdate{}, _}, &1))

    assert Repo.get(InventoryItem, item.id).quantity == 1
  end
end
