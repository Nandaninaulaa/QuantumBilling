defmodule QuantumBillingWeb.SettingsLive.TeamTest do
  @moduledoc """
  The owner-only Team page. Membership is full access to the books, so this is
  the only place it is granted.
  """
  use QuantumBillingWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import QuantumBilling.AccountsFixtures

  alias QuantumBilling.Accounts
  alias QuantumBilling.ApiKeys
  alias QuantumBilling.Businesses

  setup :register_and_log_in_owner

  describe "the sidebar" do
    test "shows the settings sidebar with Team active", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert has_element?(view, "#settings-back")
      assert has_element?(view, ~s(#settings-link-team[aria-current="page"]))
    end
  end

  describe "inviting" do
    test "sends an invitation and lists it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{
          "invitation" => %{"email" => "new@example.com", "role" => "staff"}
        })
        |> render_submit()

      assert html =~ "Invitation sent to new@example.com"
      assert html =~ "new@example.com"
      assert html =~ "Pending"
    end

    test "refuses someone already on the team", %{conn: conn, user: owner} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{"invitation" => %{"email" => owner.email, "role" => "staff"}})
        |> render_submit()

      assert html =~ "already on the team"
    end

    test "adds an existing account straight away, with no invitation", %{conn: conn} do
      other = user_fixture(%{email: "other@example.com"})
      {:ok, _} = Accounts.remove_member(Businesses.default!(), other)

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{
          "invitation" => %{"email" => "other@example.com", "role" => "staff"}
        })
        |> render_submit()

      assert html =~ "is now on the team"
      assert role(other) == "staff"
      assert Accounts.list_invitations(Businesses.default!()) == []
      assert has_element?(view, "#remove-member-#{other.id}")
    end

    test "an invited member shows as confirmed once they sign up", %{conn: conn, user: owner} do
      token = invitation_token_fixture("joined@example.com", invited_by: owner)

      {:ok, member} =
        Accounts.register_user_with_password(
          valid_registration_attributes(email: "joined@example.com"),
          token
        )

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert has_element?(view, "#user-#{member.id}-confirmation", "Confirmed")
    end

    test "says so when the email could not be sent, and lists nothing", %{conn: conn} do
      # A relay on a closed local port: refused at once, without the network.
      QuantumBilling.Settings.ensure_organization()

      QuantumBilling.Repo.update_all(QuantumBilling.Settings.Organization,
        set: [smtp_host: "127.0.0.1", smtp_port: 1, smtp_username: nil, smtp_password: nil]
      )

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{
          "invitation" => %{"email" => "new@example.com", "role" => "staff"}
        })
        |> render_submit()

      assert html =~ "could not be sent"
      refute html =~ "Invitation sent"
      assert Accounts.list_invitations(Businesses.default!()) == []
    end

    test "re-inviting replaces the pending invitation rather than adding a second" do
      owner = owner_fixture()

      _first = invitation_token_fixture("new@example.com", invited_by: owner)
      second = invitation_token_fixture("new@example.com", invited_by: owner)

      # One live token per mailbox: two would mean two accounts from one
      # decision.
      assert length(Accounts.list_invitations(Businesses.default!())) == 1
      assert Accounts.invited_email(second) == "new@example.com"
    end

    test "withdrawing an invitation kills the link", %{conn: conn, user: owner} do
      token = invitation_token_fixture("new@example.com", invited_by: owner)
      assert Accounts.invited_email(token) == "new@example.com"

      {:ok, view, _html} = live(conn, ~p"/settings/team")
      [invitation] = Accounts.list_invitations(Businesses.default!())

      html = render_click(view, "revoke", %{"id" => to_string(invitation.id)})

      assert html =~ "withdrawn"
      refute Accounts.invited_email(token)
    end
  end

  describe "a change of access takes effect in open windows" do
    # Membership is checked when a LiveView mounts, so the member's open pages
    # are disconnected; they reconnect at once and are held to the new role.
    defp watch_sessions(user) do
      token = QuantumBilling.Accounts.generate_user_session_token(user)

      Phoenix.PubSub.subscribe(
        QuantumBilling.PubSub,
        "users_sessions:#{Base.url_encode64(token)}"
      )
    end

    test "demoting an owner disconnects their sessions, and is audited", %{conn: conn, user: me} do
      other = owner_fixture()
      watch_sessions(other)
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      render_click(view, "set_role", %{"id" => to_string(other.id), "role" => "staff"})
      view |> element("#confirm-offboarding") |> render_click()

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

      assert QuantumBilling.Repo.exists?(
               from(l in QuantumBilling.Audit.AuditLog,
                 where: l.action == "member_role_changed" and l.user_id == ^me.id
               )
             )
    end

    test "removing a member disconnects their sessions, and is audited", %{conn: conn, user: me} do
      other = user_fixture()
      watch_sessions(other)
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      render_click(view, "remove", %{"id" => to_string(other.id)})
      view |> element("#confirm-offboarding") |> render_click()

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

      assert QuantumBilling.Repo.exists?(
               from(l in QuantumBilling.Audit.AuditLog,
                 where: l.action == "member_removed" and l.user_id == ^me.id
               )
             )
    end
  end

  describe "roles" do
    test "promoting and demoting", %{conn: conn} do
      staff = user_fixture(%{email: "staff@example.com"})

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html = render_click(view, "set_role", %{"id" => to_string(staff.id), "role" => "owner"})
      assert html =~ "is now owner"
      assert role(staff) == "owner"

      render_click(view, "set_role", %{"id" => to_string(staff.id), "role" => "staff"})
      html = view |> element("#confirm-offboarding") |> render_click()
      assert html =~ "is now staff"
      assert role(staff) == "staff"
    end

    test "offboarding confirmations list unrevoked API keys", %{conn: conn, user: actor} do
      target = owner_fixture(%{email: "api-owner@example.com"})
      business = Businesses.default!()

      {:ok, _} =
        ApiKeys.create_key(
          %{"name" => "Inventory sync", "scopes" => ["invoices:read"]},
          target,
          business
        )

      {:ok, _} =
        ApiKeys.create_key(
          %{"name" => "Billing export", "scopes" => ["clients:read"]},
          target,
          business
        )

      {:ok, _} =
        ApiKeys.create_key(
          %{"name" => "Current owner key", "scopes" => ["invoices:read"]},
          actor,
          business
        )

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      for action <- ["demote", "remove"] do
        view |> element("##{action}-member-#{target.id}") |> render_click()
        assert has_element?(view, "#offboard-keys", "2 API keys: Billing export, Inventory sync.")
        refute has_element?(view, "#offboard-keys", "Current owner key")
        view |> element("#cancel-offboarding") |> render_click()
        refute has_element?(view, "#offboard-dialog")
      end
    end

    test "keys are refreshed on open and a changed list requires another confirmation", %{
      conn: conn
    } do
      target = owner_fixture()
      business = Businesses.default!()
      {:ok, view, _} = live(conn, ~p"/settings/team")

      create = fn name ->
        ApiKeys.create_key(%{"name" => name, "scopes" => ["clients:read"]}, target, business)
      end

      {:ok, _} = create.("Early")
      view |> element("#demote-member-#{target.id}") |> render_click()
      assert has_element?(view, "#offboard-keys", "1 API key: Early")
      {:ok, _} = create.("Late")
      view |> element("#confirm-offboarding") |> render_click()
      assert role(target) == "owner"
      assert has_element?(view, "#offboard-keys", "2 API keys: Late, Early")
      render_click(view, "confirm_offboarding", %{"review" => "expired"})
      assert role(target) == "owner"
      view |> element("#confirm-offboarding") |> render_click()
      assert role(target) == "staff"
      assert ApiKeys.creator_keys(business, target) == []
    end

    for action <- ["demote", "remove"] do
      test "stale owner cannot #{action} a member or revoke their keys", %{
        conn: conn,
        user: actor
      } do
        action = unquote(action)
        business = Businesses.default!()
        target = owner_fixture()

        {:ok, %{key: key, raw: raw}} =
          ApiKeys.create_key(%{"name" => "Target", "scopes" => ["invoices:read"]}, target, business)

        {:ok, view, _html} = live(conn, ~p"/settings/team")
        view |> element("##{action}-member-#{target.id}") |> render_click()
        assert has_element?(view, "#offboard-keys", "Target")

        # Change access without broadcasting a disconnect, reproducing the stale socket window.
        assert {:ok, _} = Accounts.set_role(business, actor, "staff", target)

        if action == "demote" do
          assert {:error, :not_owner} = Accounts.set_role(business, target, "staff", actor)
        else
          assert {:error, :not_owner} = Accounts.remove_member(business, target, actor)
        end

        html = view |> element("#confirm-offboarding") |> render_click()
        assert html =~ "Only an owner of this business can"
        assert role(target) == "owner"
        assert is_nil(ApiKeys.get_key(business, key.id).revoked_at)
        assert {:ok, _} = ApiKeys.authenticate(raw)
      end
    end

    test "invalid role events do not crash the team page", %{conn: conn, user: owner} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert render_click(view, "set_role", %{"id" => to_string(owner.id), "role" => "admin"}) =~
               "Choose Owner or Staff."

      assert role(owner) == "owner"
    end

    test "the last owner cannot be demoted", %{conn: conn, user: owner} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html = render_click(view, "set_role", %{"id" => to_string(owner.id), "role" => "staff"})

      # A business with no owner has nobody who can invite, administer
      # credentials or export the data, and no way back short of a console.
      assert html =~ "only owner"
      assert role(owner) == "owner"

      html = render_click(view, "remove", %{"id" => to_string(owner.id)})
      assert html =~ "only owner"
      assert role(owner) == "owner"
    end

    test "removing takes someone out of this business only", %{conn: conn} do
      staff = user_fixture(%{email: "staff@example.com"})

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      view |> element("#remove-member-#{staff.id}") |> render_click()
      view |> element("#confirm-offboarding") |> render_click()

      assert role(staff) == nil
      refute has_element?(view, "#remove-member-#{staff.id}")
      # The account itself stays.
      assert Accounts.get_user_by_email("staff@example.com")
    end

    test "an unknown role is refused" do
      staff = user_fixture()

      assert {:error, changeset} = Accounts.set_role(Businesses.default!(), staff, "superuser")
      assert {"is invalid", _} = changeset.errors[:role]
    end
  end

  describe "a role cannot be granted to yourself" do
    test "the profile form ignores a submitted role", %{conn: conn, user: owner} do
      staff = user_fixture(%{email: "staff@example.com"})

      {:ok, _updated} =
        Accounts.update_user_profile(staff, %{
          "full_name" => "Staff Person",
          "role" => "owner"
        })

      assert role(staff) == "staff"
      assert role(owner) == "owner"
      assert conn
    end
  end

  test "a staff account cannot reach this page" do
    conn = log_in_user(build_conn(), user_fixture())

    assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, ~p"/settings/team")
  end

  describe "creating an account" do
    defp account_params(overrides \\ %{}) do
      Map.merge(
        %{
          "username" => unique_username(),
          "email" => "made@example.com",
          "password" => "temporary pass 1",
          "password_confirmation" => "temporary pass 1",
          "role" => "staff"
        },
        overrides
      )
    end

    test "sits beside the invite form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert has_element?(view, "#invite-form")
      assert has_element?(view, "#create-account-form")
      assert has_element?(view, "#create-account-submit")
    end

    test "adds the account to this business, waiting for its own password", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      view
      |> form("#create-account-form", %{"account" => account_params(%{"role" => "owner"})})
      |> render_submit()

      user = Accounts.get_user_by_email("made@example.com")
      assert user.password_change_required
      assert role(user) == "owner"
      assert has_element?(view, "#user-#{user.id}")
      assert has_element?(view, "#user-#{user.id}-confirmation", "Must set password")
      refute render(view) =~ "temporary pass 1"
    end

    test "refuses an email that already has an account", %{conn: conn} do
      existing = user_fixture(%{email: "taken@example.com"})
      {:ok, _} = Accounts.remove_member(Businesses.default!(), existing)
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#create-account-form", %{
          "account" => account_params(%{"email" => "TAKEN@example.com"})
        })
        |> render_submit()

      assert html =~ "Use Invite someone to add it"
      assert role(existing) == nil
      refute Accounts.get_user_by_email("taken@example.com").password_change_required
    end

    @tag token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -30, :minute)
    test "needs a recent sign-in", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#create-account-form", %{"account" => account_params()})
        |> render_submit()

      assert html =~ "sign in again"
      refute Accounts.get_user_by_email("made@example.com")
    end
  end
end
