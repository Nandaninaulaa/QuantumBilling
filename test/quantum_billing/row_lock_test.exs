defmodule QuantumBilling.RowLockTest do
  # Shared sandbox connections serialize callers before PostgreSQL sees them.
  # Use committed fixtures on dedicated connections and clean up only our rows.
  use ExUnit.Case, async: false
  require Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias QuantumBilling.Audit.AuditLog
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Quotations.Quotation
  alias QuantumBilling.{Businesses, Payments, Quotations, Repo}

  defp independent(fun) do
    Sandbox.unboxed_run(Repo, fn -> Repo.with_business(Businesses.default!(), fun) end)
  end

  defp competitor(fun) do
    parent = self()

    task =
      Task.async(fn ->
        independent(fn ->
          %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:competitor, pid})
          fun.()
        end)
      end)

    try do
      assert_receive {:competitor, pid}, 3000
      assert_blocked(pid, 200)
      task
    rescue
      error ->
        Task.shutdown(task, :brutal_kill)
        reraise error, __STACKTRACE__
    end
  end

  defp assert_blocked(_pid, 0), do: flunk("second connection did not wait for FOR UPDATE")

  defp assert_blocked(pid, attempts) do
    Repo.query!("SELECT pg_stat_clear_snapshot()")

    sql = """
    SELECT 1 FROM pg_stat_activity
    WHERE pid = $1 AND pg_backend_pid() = ANY(pg_blocking_pids(pid))
      AND query LIKE 'SELECT %' AND wait_event_type = 'Lock'
    """

    if Repo.query!(sql, [pid]).rows == [] do
      Process.sleep(10)
      assert_blocked(pid, attempts - 1)
    end
  end

  test "acceptance waits for an edit and rejects the previous revision" do
    independent(fn ->
      today = Date.utc_today()

      quote =
        Repo.insert!(%Quotation{
          number: "T#{System.unique_integer([:positive])}",
          client_name: "Lock test",
          quotation_date: today,
          valid_until: Date.add(today, 10),
          public_token: Quotation.generate_public_token()
        })

      try do
        {:ok, accept} =
          Repo.transaction(fn ->
            Repo.update!(Ecto.Changeset.change(quote, revision: quote.revision + 1))
            competitor(fn -> Quotations.accept(nil, quote, quote.revision) end)
          end)

        assert Task.await(accept) == {:error, :stale_revision}
        assert Repo.reload!(quote).status == "Draft"
      after
        Repo.delete_all(
          Ecto.Query.where(
            AuditLog,
            [l],
            l.action == "quotation_accepted" and l.resource_type == "Quotation" and
              l.resource_id == ^to_string(quote.id)
          )
        )

        Repo.delete!(quote)
      end
    end)
  end

  test "a simultaneous link request waits and reuses the provider response" do
    previous = Req.default_options()
    keys = ["RAZORPAY_KEY_ID", "RAZORPAY_KEY_SECRET"]
    old = Enum.map(keys, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Req.default_options(previous)

      for {key, value} <- old do
        if value, do: System.put_env(key, value), else: System.delete_env(key)
      end
    end)

    for key <- keys, do: System.put_env(key, "test")
    Req.default_options(plug: {Req.Test, __MODULE__})
    Req.Test.set_req_test_to_shared()
    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(parent, :provider_called)
      Req.Test.json(conn, %{"id" => "plink_lock", "short_url" => "https://rzp.io/i/lock"})
    end)

    independent(fn ->
      invoice =
        Repo.insert!(%Invoice{
          invoice_number: "T#{System.unique_integer([:positive])}",
          invoice_date: Date.utc_today(),
          client_name: "Lock test",
          grand_total: 12300,
          currency: "INR"
        })

      try do
        {:ok, second} =
          Repo.transaction(fn ->
            assert {:ok, _} = Payments.generate_payment_link(invoice)
            competitor(fn -> Payments.generate_payment_link(invoice) end)
          end)

        assert {:ok, %{razorpay_payment_link_id: "plink_lock"}} = Task.await(second)
        assert_received :provider_called
        refute_received :provider_called
      after
        Repo.delete_all(
          Ecto.Query.where(
            AuditLog,
            [l],
            l.action == "generate_payment_link" and l.resource_id == ^to_string(invoice.id)
          )
        )

        Repo.delete!(invoice)
      end
    end)
  end
end
