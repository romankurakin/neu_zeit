defmodule NeuZeit.Constraints.HardTest do
  use ExUnit.Case, async: true

  alias Ecto.Association.NotLoaded
  alias NeuZeit.Catalog.{CourseComponent, Room, Session, SlotProfile, Teacher}
  alias NeuZeit.Constraints.Hard
  alias NeuZeit.Planning.Placement

  defp grid, do: NeuZeit.Config.grid!()

  defp valid_placement(session_overrides \\ %{}, placement_overrides \\ %{}) do
    room = %Room{id: Ecto.UUID.generate(), name: "101"}
    teacher = %Teacher{id: Ecto.UUID.generate(), name: "A. Weber", availability_cells: []}
    component = %CourseComponent{id: Ecto.UUID.generate(), allowed_rooms: [room]}

    session =
      struct!(
        %Session{
          id: Ecto.UUID.generate(),
          term_id: Ecto.UUID.generate(),
          teacher_id: teacher.id,
          teacher: teacher,
          cohorts: [],
          slot_profile_id: nil,
          slot_profile: nil,
          duration_slots: 1,
          week_mask: [1, 2],
          delivery_mode: :in_person,
          course_component: component
        },
        session_overrides
      )

    struct!(
      %Placement{
        id: Ecto.UUID.generate(),
        term_id: session.term_id,
        session_id: session.id,
        session: session,
        room_id: room.id,
        room: room,
        day: 1,
        slot: 1,
        duration_slots: 1,
        week_mask: [1, 2]
      },
      placement_overrides
    )
  end

  test "accepts a placement whose session has no slot profile" do
    assert Hard.check_placements([valid_placement()], grid()) == []
  end

  test "raises when slot_profile is not preloaded for a session with slot_profile_id" do
    placement =
      valid_placement(%{
        slot_profile_id: Ecto.UUID.generate(),
        slot_profile: %NotLoaded{__field__: :slot_profile, __owner__: Session}
      })

    assert_raise ArgumentError, ~r/slot_profile/, fn ->
      Hard.check_placements([placement], grid())
    end
  end

  test "raises when slot_profile.cells is not preloaded" do
    profile_id = Ecto.UUID.generate()

    placement =
      valid_placement(%{
        slot_profile_id: profile_id,
        slot_profile: %SlotProfile{
          id: profile_id,
          cells: %NotLoaded{__field__: :cells, __owner__: SlotProfile}
        }
      })

    assert_raise ArgumentError, ~r/slot_profile\.cells/, fn ->
      Hard.check_placements([placement], grid())
    end
  end

  test "raises when teacher is not preloaded" do
    placement =
      valid_placement(%{
        teacher: %NotLoaded{__field__: :teacher, __owner__: Session}
      })

    assert_raise ArgumentError, ~r/session\.teacher/, fn ->
      Hard.check_placements([placement], grid())
    end
  end

  test "raises when teacher.availability_cells is not preloaded" do
    placement =
      valid_placement(%{
        teacher: %Teacher{
          id: Ecto.UUID.generate(),
          name: "A. Weber",
          availability_cells: %NotLoaded{__field__: :availability_cells, __owner__: Teacher}
        }
      })

    assert_raise ArgumentError, ~r/availability_cells/, fn ->
      Hard.check_placements([placement], grid())
    end
  end

  test "raises when duration_slots is missing instead of falling back to 1" do
    placement = valid_placement(%{duration_slots: nil}, %{duration_slots: nil})

    assert_raise ArgumentError, ~r/duration_slots/, fn ->
      Hard.check_placements([placement], grid())
    end
  end
end
